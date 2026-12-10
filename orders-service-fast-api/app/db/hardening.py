from sqlalchemy import Engine

from app.db.session import migration_engine


def apply_hardening(bind: Engine = migration_engine) -> None:
    """
    Defensa en profundidad a nivel de PostgreSQL.

    ``Base.metadata.create_all`` crea tablas y restricciones CHECK/UNIQUE.
    Este módulo agrega los controles que no pueden expresarse como un CHECK
    simple: consistencia del total, inmutabilidad, transiciones de estado y
    auditoría append-only.

    Es idempotente: se ejecuta en cada arranque del microservicio.
    """

    with bind.begin() as connection:
        for statement in STATEMENTS:
            connection.exec_driver_sql(statement)


STATEMENTS: list[str] = [
    # ============================================================
    # 1. GUARDA DE ITEMS: no se modifican pedidos ya decididos
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_order_items_guard()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    DECLARE
      v_order_id UUID;
      v_status VARCHAR(20);
    BEGIN
      IF TG_OP = 'DELETE' THEN
        v_order_id := OLD.order_id;
      ELSE
        v_order_id := NEW.order_id;
      END IF;

      SELECT status INTO v_status
      FROM orders
      WHERE id = v_order_id;

      IF v_status IS NULL THEN
        RAISE EXCEPTION 'El pedido asociado al item no existe';
      END IF;

      IF v_status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'No se pueden modificar items de un pedido ya decidido';
      END IF;

      IF TG_OP = 'DELETE' THEN
        RETURN OLD;
      END IF;

      RETURN NEW;
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_order_items_guard ON order_items",
    """
    CREATE TRIGGER trg_order_items_guard
    BEFORE INSERT OR UPDATE OR DELETE ON order_items
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_order_items_guard()
    """,
    # ============================================================
    # 2. GUARDA DE PEDIDO: cliente/total inmutables y transiciones válidas
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_orders_guard_update()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
      IF NEW.customer_id <> OLD.customer_id
         OR NEW.customer_email <> OLD.customer_email
         OR NEW.customer_role <> OLD.customer_role THEN
        RAISE EXCEPTION 'El cliente y su rol son inmutables en un pedido';
      END IF;

      IF NEW.total <> OLD.total THEN
        RAISE EXCEPTION 'El total del pedido es inmutable; se calcula desde los items';
      END IF;

      IF OLD.status <> 'PENDIENTE' THEN
        RAISE EXCEPTION 'Un pedido ya decidido es inmutable (no se altera estado, decision ni comentarios)';
      END IF;

      IF NEW.status IN ('APROBADA', 'RECHAZADA')
         AND NEW.decided_by = NEW.customer_id THEN
        RAISE EXCEPTION 'Un cliente no puede aprobar ni rechazar su propio pedido';
      END IF;

      RETURN NEW;
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_orders_guard_update ON orders",
    """
    CREATE TRIGGER trg_orders_guard_update
    BEFORE UPDATE ON orders
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_orders_guard_update()
    """,
    # ============================================================
    # 3. CONSISTENCIA: total del pedido = suma de subtotales
    #    (constraint triggers diferidos: se validan al COMMIT)
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_assert_order_total()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    DECLARE
      v_order_id UUID;
      v_items INTEGER;
      v_sum NUMERIC(14, 2);
      v_total NUMERIC(12, 2);
    BEGIN
      IF TG_TABLE_NAME = 'orders' THEN
        IF TG_OP = 'DELETE' THEN
          RETURN NULL;
        END IF;
        v_order_id := NEW.id;
      ELSE
        IF TG_OP = 'DELETE' THEN
          v_order_id := OLD.order_id;
        ELSE
          v_order_id := NEW.order_id;
        END IF;
      END IF;

      SELECT COUNT(*), COALESCE(SUM(subtotal), 0)
      INTO v_items, v_sum
      FROM order_items
      WHERE order_id = v_order_id;

      SELECT total INTO v_total
      FROM orders
      WHERE id = v_order_id;

      IF v_items = 0 THEN
        RAISE EXCEPTION 'El pedido debe tener al menos un item';
      END IF;

      IF v_total IS NULL OR v_total <= 0 OR v_total <> v_sum THEN
        RAISE EXCEPTION 'El total del pedido no coincide con la suma de sus items';
      END IF;

      RETURN NULL;
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_orders_total_consistency ON orders",
    """
    CREATE CONSTRAINT TRIGGER trg_orders_total_consistency
    AFTER INSERT OR UPDATE ON orders
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_assert_order_total()
    """,
    "DROP TRIGGER IF EXISTS trg_order_items_total_consistency ON order_items",
    """
    CREATE CONSTRAINT TRIGGER trg_order_items_total_consistency
    AFTER INSERT OR UPDATE OR DELETE ON order_items
    DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_assert_order_total()
    """,
    # ============================================================
    # 4. AUDITORÍA APPEND-ONLY
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_order_audit_immutable()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
      RAISE EXCEPTION 'La auditoria de pedidos es append-only: no se permite modificarla ni eliminarla';
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_order_audit_immutable ON order_audit",
    """
    CREATE TRIGGER trg_order_audit_immutable
    BEFORE UPDATE OR DELETE ON order_audit
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_order_audit_immutable()
    """,
    "DROP TRIGGER IF EXISTS trg_order_audit_truncate ON order_audit",
    """
    CREATE TRIGGER trg_order_audit_truncate
    BEFORE TRUNCATE ON order_audit
    FOR EACH STATEMENT
    EXECUTE FUNCTION secure_shop_order_audit_immutable()
    """,
    # ============================================================
    # 5. AUDITORÍA DE PEDIDOS
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_order_audit_orders()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    BEGIN
      INSERT INTO order_audit (table_name, action, order_id, detail)
      VALUES (
        'orders',
        TG_OP,
        NEW.id,
        jsonb_build_object(
          'customer_id', NEW.customer_id,
          'customer_email', NEW.customer_email,
          'status', NEW.status,
          'total', NEW.total,
          'currency', NEW.currency,
          'decided_by', NEW.decided_by
        )
      );

      RETURN NEW;
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_order_audit_orders ON orders",
    """
    CREATE TRIGGER trg_order_audit_orders
    AFTER INSERT OR UPDATE ON orders
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_order_audit_orders()
    """,
    # ============================================================
    # 6. AUDITORÍA DE ITEMS
    # ============================================================
    """
    CREATE OR REPLACE FUNCTION secure_shop_order_audit_items()
    RETURNS trigger
    LANGUAGE plpgsql
    AS $$
    DECLARE
      v_order_id UUID;
      v_detail JSONB;
    BEGIN
      /*
       * En un trigger de DELETE, NEW no esta asignado: no se puede
       * referenciar NEW.columna. Se elige la fila segun la operacion.
       */
      IF TG_OP = 'DELETE' THEN
        v_order_id := OLD.order_id;
        v_detail := jsonb_build_object(
          'product_id', OLD.product_id,
          'sku', OLD.product_sku,
          'quantity', OLD.quantity,
          'unit_price', OLD.unit_price,
          'subtotal', OLD.subtotal
        );
      ELSE
        v_order_id := NEW.order_id;
        v_detail := jsonb_build_object(
          'product_id', NEW.product_id,
          'sku', NEW.product_sku,
          'quantity', NEW.quantity,
          'unit_price', NEW.unit_price,
          'subtotal', NEW.subtotal
        );
      END IF;

      INSERT INTO order_audit (table_name, action, order_id, detail)
      VALUES (
        'order_items',
        TG_OP,
        v_order_id,
        v_detail
      );

      IF TG_OP = 'DELETE' THEN
        RETURN OLD;
      END IF;

      RETURN NEW;
    END;
    $$
    """,
    "DROP TRIGGER IF EXISTS trg_order_audit_items ON order_items",
    """
    CREATE TRIGGER trg_order_audit_items
    AFTER INSERT OR UPDATE OR DELETE ON order_items
    FOR EACH ROW
    EXECUTE FUNCTION secure_shop_order_audit_items()
    """,
]
