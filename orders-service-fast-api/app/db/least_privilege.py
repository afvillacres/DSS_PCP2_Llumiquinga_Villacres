"""
Mínimo privilegio en la base de datos de Órdenes.

La cuenta dueña (DB_USER) crea el esquema y los controles al arrancar y,
con este módulo, crea/actualiza la cuenta de EJECUCIÓN (DB_APP_USER) con
solo los permisos que el servicio necesita:

    orders       SELECT, INSERT, UPDATE   (crear pedido, aprobar/rechazar)
    order_items  SELECT, INSERT           (crear líneas del pedido)
    order_audit  SELECT, INSERT           (los triggers registran eventos)
    secuencias   USAGE, SELECT            (ids autoincrementales)

No recibe DELETE, TRUNCATE, ni privilegios de DDL (CREATE/ALTER/DROP),
ni SUPERUSER/CREATEDB/CREATEROLE. Si se roba su contraseña, no puede borrar
pedidos, alterar la auditoría ni modificar el esquema.

Es idempotente: se ejecuta en cada arranque.
"""

from psycopg import sql
from sqlalchemy import Engine

from app.core.config import settings
from app.db.session import migration_engine

TABLE_PRIVILEGES = {
    "orders": "SELECT, INSERT, UPDATE",
    "order_items": "SELECT, INSERT",
    "order_audit": "SELECT, INSERT",
}


def apply_least_privilege(bind: Engine = migration_engine) -> None:
    if not settings.least_privilege_enabled:
        return

    user = settings.DB_APP_USER
    password = settings.DB_APP_PASSWORD
    role = sql.Identifier(user)

    with bind.connect() as connection:
        raw = connection.connection.driver_connection  # conexión psycopg
        with raw.transaction():
            exists = raw.execute(
                "SELECT 1 FROM pg_roles WHERE rolname = %s", (user,)
            ).fetchone()
            if exists is None:
                raw.execute(sql.SQL("CREATE ROLE {} LOGIN").format(role))

            raw.execute(
                sql.SQL(
                    "ALTER ROLE {} WITH LOGIN PASSWORD {} NOSUPERUSER NOCREATEDB "
                    "NOCREATEROLE NOREPLICATION NOBYPASSRLS CONNECTION LIMIT 40"
                ).format(role, sql.Literal(password))
            )

            database = raw.execute("SELECT current_database()").fetchone()[0]
            raw.execute(sql.SQL("REVOKE CREATE ON SCHEMA public FROM PUBLIC"))
            raw.execute(sql.SQL("GRANT CONNECT ON DATABASE {} TO {}").format(sql.Identifier(database), role))
            raw.execute(sql.SQL("GRANT USAGE ON SCHEMA public TO {}").format(role))
            raw.execute(sql.SQL("REVOKE CREATE ON SCHEMA public FROM {}").format(role))

            for table, privileges in TABLE_PRIVILEGES.items():
                raw.execute(sql.SQL("REVOKE ALL ON TABLE {} FROM {}").format(sql.Identifier(table), role))
                raw.execute(
                    sql.SQL("GRANT " + privileges + " ON TABLE {} TO {}").format(sql.Identifier(table), role)
                )

            raw.execute(sql.SQL("GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO {}").format(role))
