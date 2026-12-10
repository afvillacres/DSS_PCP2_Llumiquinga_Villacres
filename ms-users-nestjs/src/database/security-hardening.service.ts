import { Injectable, Logger, OnModuleInit } from '@nestjs/common';
import { DataSource } from 'typeorm';

/**
 * Endurecimiento a nivel de base de datos.
 *
 * El enunciado exige defensa en profundidad: las reglas críticas no deben
 * vivir solo en el backend. Este servicio instala, de forma idempotente,
 * restricciones y triggers directamente en PostgreSQL:
 *
 * 1. Auditoría append-only (no se puede UPDATE/DELETE/TRUNCATE).
 * 2. Un administrador no puede modificar sus propios roles.
 * 3. Un ADMIN no puede tener simultáneamente roles CLIENTE/OPERADOR.
 * 4. Se auditan los cambios de roles y los cambios sensibles de usuarios.
 */
@Injectable()
export class SecurityHardeningService implements OnModuleInit {
  private readonly logger = new Logger(SecurityHardeningService.name);

  constructor(private readonly dataSource: DataSource) {}

  async onModuleInit(): Promise<void> {
    const queryRunner = this.dataSource.createQueryRunner();

    await queryRunner.connect();

    try {
      for (const statement of STATEMENTS) {
        await queryRunner.query(statement);
      }

      this.logger.log('Controles de base de datos de Usuarios instalados');
    } finally {
      await queryRunner.release();
    }
  }
}

const STATEMENTS: string[] = [
  /*
   * ========================================================
   * AUDITORÍA APPEND-ONLY
   * ========================================================
   */
  `
  CREATE TABLE IF NOT EXISTS audit_log (
    id BIGSERIAL PRIMARY KEY,
    tabla VARCHAR(64) NOT NULL,
    accion VARCHAR(16) NOT NULL,
    actor_id UUID NULL,
    detalle JSONB NOT NULL DEFAULT '{}'::jsonb,
    fecha TIMESTAMPTZ NOT NULL DEFAULT now()
  )
  `,
  `
  CREATE INDEX IF NOT EXISTS idx_audit_log_fecha
  ON audit_log (fecha DESC)
  `,
  `
  CREATE OR REPLACE FUNCTION secure_shop_audit_immutable()
  RETURNS trigger
  LANGUAGE plpgsql
  AS $$
  BEGIN
    RAISE EXCEPTION 'El registro de auditoria es append-only: no se permite modificarlo ni eliminarlo';
  END;
  $$
  `,
  `
  DROP TRIGGER IF EXISTS trg_audit_log_immutable ON audit_log
  `,
  `
  CREATE TRIGGER trg_audit_log_immutable
  BEFORE UPDATE OR DELETE ON audit_log
  FOR EACH ROW
  EXECUTE FUNCTION secure_shop_audit_immutable()
  `,
  `
  DROP TRIGGER IF EXISTS trg_audit_log_truncate ON audit_log
  `,
  `
  CREATE TRIGGER trg_audit_log_truncate
  BEFORE TRUNCATE ON audit_log
  FOR EACH STATEMENT
  EXECUTE FUNCTION secure_shop_audit_immutable()
  `,

  /*
   * ========================================================
   * GUARDAS SOBRE user_roles
   * ========================================================
   */
  `
  CREATE OR REPLACE FUNCTION secure_shop_guard_user_roles()
  RETURNS trigger
  LANGUAGE plpgsql
  AS $$
  DECLARE
    v_actor_text TEXT;
    v_new_role TEXT;
    v_has_admin BOOLEAN;
    v_has_commercial BOOLEAN;
  BEGIN
    v_actor_text := current_setting('app.actor_id', true);

    IF v_actor_text IS NOT NULL
       AND v_actor_text <> ''
       AND NEW.user_id = v_actor_text::uuid THEN
      RAISE EXCEPTION 'Un administrador no puede modificar sus propios roles (escalada de privilegios)';
    END IF;

    SELECT UPPER(rol) INTO v_new_role
    FROM roles
    WHERE id = NEW.role_id;

    SELECT EXISTS (
      SELECT 1
      FROM user_roles ur
      JOIN roles r ON r.id = ur.role_id
      WHERE ur.user_id = NEW.user_id
        AND ur.estado = TRUE
        AND r.estado = TRUE
        AND UPPER(r.rol) = 'ADMIN'
    ) INTO v_has_admin;

    SELECT EXISTS (
      SELECT 1
      FROM user_roles ur
      JOIN roles r ON r.id = ur.role_id
      WHERE ur.user_id = NEW.user_id
        AND ur.estado = TRUE
        AND r.estado = TRUE
        AND UPPER(r.rol) IN ('CLIENTE', 'OPERADOR')
    ) INTO v_has_commercial;

    IF v_new_role = 'ADMIN' AND v_has_commercial THEN
      RAISE EXCEPTION 'Un usuario con roles de compra u operacion no puede ser ADMIN';
    END IF;

    IF v_new_role IN ('CLIENTE', 'OPERADOR') AND v_has_admin THEN
      RAISE EXCEPTION 'Un ADMIN no puede adquirir roles de compra u operacion (autocompra)';
    END IF;

    RETURN NEW;
  END;
  $$
  `,
  `
  DROP TRIGGER IF EXISTS trg_guard_user_roles ON user_roles
  `,
  `
  CREATE TRIGGER trg_guard_user_roles
  BEFORE INSERT OR UPDATE ON user_roles
  FOR EACH ROW
  EXECUTE FUNCTION secure_shop_guard_user_roles()
  `,

  /*
   * ========================================================
   * AUDITORÍA DE ASIGNACIONES DE ROL
   * ========================================================
   */
  `
  CREATE OR REPLACE FUNCTION secure_shop_audit_user_roles()
  RETURNS trigger
  LANGUAGE plpgsql
  AS $$
  DECLARE
    v_actor_text TEXT;
    v_actor UUID;
    v_user_id UUID;
    v_role_id UUID;
  BEGIN
    v_actor_text := current_setting('app.actor_id', true);

    IF v_actor_text IS NOT NULL AND v_actor_text <> '' THEN
      v_actor := v_actor_text::uuid;
    END IF;

    /*
     * En un trigger de DELETE, NEW no esta asignado: no se puede
     * referenciar NEW.columna. Se elige la fila segun la operacion.
     */
    IF TG_OP = 'DELETE' THEN
      v_user_id := OLD.user_id;
      v_role_id := OLD.role_id;
    ELSE
      v_user_id := NEW.user_id;
      v_role_id := NEW.role_id;
    END IF;

    INSERT INTO audit_log (tabla, accion, actor_id, detalle)
    VALUES (
      'user_roles',
      TG_OP,
      v_actor,
      jsonb_build_object(
        'user_id', v_user_id,
        'role_id', v_role_id
      )
    );

    IF TG_OP = 'DELETE' THEN
      RETURN OLD;
    END IF;

    RETURN NEW;
  END;
  $$
  `,
  `
  DROP TRIGGER IF EXISTS trg_audit_user_roles ON user_roles
  `,
  `
  CREATE TRIGGER trg_audit_user_roles
  AFTER INSERT OR DELETE ON user_roles
  FOR EACH ROW
  EXECUTE FUNCTION secure_shop_audit_user_roles()
  `,

  /*
   * ========================================================
   * AUDITORÍA DE USUARIOS
   * ========================================================
   */
  `
  CREATE OR REPLACE FUNCTION secure_shop_audit_users()
  RETURNS trigger
  LANGUAGE plpgsql
  AS $$
  DECLARE
    v_actor_text TEXT;
    v_actor UUID;
  BEGIN
    v_actor_text := current_setting('app.actor_id', true);

    IF v_actor_text IS NOT NULL AND v_actor_text <> '' THEN
      v_actor := v_actor_text::uuid;
    END IF;

    IF TG_OP = 'INSERT' THEN
      INSERT INTO audit_log (tabla, accion, actor_id, detalle)
      VALUES (
        'users',
        'INSERT',
        v_actor,
        jsonb_build_object(
          'user_id', NEW.id,
          'username', NEW.username,
          'email', NEW.email,
          'estado', NEW.estado,
          'email_verified', NEW.email_verified
        )
      );
    ELSIF TG_OP = 'UPDATE' AND (
      OLD.email IS DISTINCT FROM NEW.email
      OR OLD.estado IS DISTINCT FROM NEW.estado
      OR OLD.email_verified IS DISTINCT FROM NEW.email_verified
    ) THEN
      INSERT INTO audit_log (tabla, accion, actor_id, detalle)
      VALUES (
        'users',
        'UPDATE',
        v_actor,
        jsonb_build_object(
          'user_id', NEW.id,
          'email_anterior', OLD.email,
          'email_nuevo', NEW.email,
          'estado_anterior', OLD.estado,
          'estado_nuevo', NEW.estado,
          'verificado_anterior', OLD.email_verified,
          'verificado_nuevo', NEW.email_verified
        )
      );
    END IF;

    RETURN NEW;
  END;
  $$
  `,
  `
  DROP TRIGGER IF EXISTS trg_audit_users ON users
  `,
  `
  CREATE TRIGGER trg_audit_users
  AFTER INSERT OR UPDATE ON users
  FOR EACH ROW
  EXECUTE FUNCTION secure_shop_audit_users()
  `,
];
