"""
Seed de órdenes de ejemplo (job de un solo uso: servicio `orders-seed`).

Carga órdenes COHERENTES con los otros servicios:
  - los clientes y el operador se buscan en user_db por username
    (deben existir, estar activos y tener el rol correcto);
  - los productos se buscan en product_db por SKU (activos, no eliminados)
    y se copia su precio, SKU y nombre reales.

Todo se inserta en order_db en UNA sola transacción, respetando las
restricciones y triggers (total = suma de subtotales, nadie aprueba su
propio pedido, etc.). Es idempotente: si ya existen órdenes [SEED], no
vuelve a insertarlas.

Ejecución manual:  docker compose run --rm orders-seed
"""

import os
import sys
import uuid
from decimal import ROUND_HALF_UP, Decimal

import psycopg

SEED_TAG = "[SEED]"
CENT = Decimal("0.01")

ORDERS = [
    {
        "customer": "mgomez",
        "items": [("PROD-002", 2), ("PROD-003", 1)],
        "observacion": f"{SEED_TAG} Pedido pendiente de ejemplo",
        "decision": None,
    },
    {
        "customer": "lcastro",
        "items": [("PROD-004", 1), ("PROD-005", 2)],
        "observacion": f"{SEED_TAG} Pedido aprobado de ejemplo",
        "decision": ("APROBADA", "amendoza", "Aprobado en la carga de ejemplo"),
    },
    {
        "customer": "cvega",  # usuario multirrol (CLIENTE + OPERADOR)
        "items": [("PROD-001", 1)],
        "observacion": f"{SEED_TAG} Pedido rechazado de ejemplo",
        "decision": ("RECHAZADA", "amendoza", "Rechazado en la carga de ejemplo"),
    },
]


def connect(prefix: str) -> psycopg.Connection:
    return psycopg.connect(
        host=os.environ[f"{prefix}_HOST"],
        port=int(os.environ.get(f"{prefix}_PORT", "5432")),
        dbname=os.environ[f"{prefix}_NAME"],
        user=os.environ[f"{prefix}_USER"],
        password=os.environ[f"{prefix}_PASSWORD"],
        connect_timeout=10,
    )


def load_users(usernames: list[str]) -> dict[str, dict]:
    sql = """
        SELECT u.id, u.username, u.email,
               COALESCE(array_agg(r.rol) FILTER (WHERE r.rol IS NOT NULL), '{}') AS roles
          FROM users u
          LEFT JOIN user_roles ur ON ur.user_id = u.id AND ur.estado
          LEFT JOIN roles r ON r.id = ur.role_id AND r.estado
         WHERE u.username = ANY(%s)
           AND u.estado
           AND u.fecha_eliminacion IS NULL
         GROUP BY u.id, u.username, u.email
    """
    with connect("SEED_USERS_DB") as conn:
        rows = conn.execute(sql, (usernames,)).fetchall()
    return {
        username: {"id": uid, "email": email, "roles": {r.upper() for r in roles}}
        for uid, username, email, roles in rows
    }


def load_products(skus: list[str]) -> dict[str, dict]:
    sql = """
        SELECT id, sku, nombre, precio_venta
          FROM products
         WHERE sku = ANY(%s)
           AND estado
           AND fecha_eliminacion IS NULL
    """
    with connect("SEED_PRODUCTS_DB") as conn:
        rows = conn.execute(sql, (skus,)).fetchall()
    return {
        sku: {"id": pid, "nombre": nombre, "precio": Decimal(precio).quantize(CENT)}
        for pid, sku, nombre, precio in rows
    }


def main() -> int:
    with connect("DB") as orders_db:
        already = orders_db.execute(
            "SELECT count(*) FROM orders WHERE observacion LIKE %s", (f"{SEED_TAG}%",)
        ).fetchone()[0]
    if already:
        print(f"Órdenes de ejemplo ya cargadas ({already}); no se repite el seed.")
        return 0

    usernames = sorted({o["customer"] for o in ORDERS} | {o["decision"][1] for o in ORDERS if o["decision"]})
    skus = sorted({sku for o in ORDERS for sku, _ in o["items"]})
    users = load_users(usernames)
    products = load_products(skus)

    # Coherencia entre servicios: todo lo referenciado debe existir
    errors = [f"usuario inexistente o inactivo: {u}" for u in usernames if u not in users]
    errors += [f"producto inexistente o inactivo: {s}" for s in skus if s not in products]
    for order in ORDERS:
        customer = users.get(order["customer"])
        if customer and "CLIENTE" not in customer["roles"]:
            errors.append(f"{order['customer']} no tiene el rol CLIENTE")
        if order["decision"]:
            decider = users.get(order["decision"][1])
            if decider and "OPERADOR" not in decider["roles"]:
                errors.append(f"{order['decision'][1]} no tiene el rol OPERADOR")
    if errors:
        print("No se pudo cargar el seed de órdenes:\n  - " + "\n  - ".join(errors))
        return 1

    with connect("DB") as orders_db:
        with orders_db.transaction():  # orden + ítems + decisión: todo o nada
            for order in ORDERS:
                customer = users[order["customer"]]
                lines = []
                for sku, quantity in order["items"]:
                    product = products[sku]
                    subtotal = (product["precio"] * quantity).quantize(CENT, ROUND_HALF_UP)
                    lines.append((product, sku, quantity, subtotal))
                total = sum((line[3] for line in lines), Decimal("0.00"))

                order_id = uuid.uuid4()
                orders_db.execute(
                    """
                    INSERT INTO orders (id, customer_id, customer_email, customer_role,
                                        status, total, currency, observacion)
                    VALUES (%s, %s, %s, 'CLIENTE', 'PENDIENTE', %s, 'USD', %s)
                    """,
                    (order_id, customer["id"], customer["email"], total, order["observacion"]),
                )
                for product, sku, quantity, subtotal in lines:
                    orders_db.execute(
                        """
                        INSERT INTO order_items (id, order_id, product_id, product_sku,
                                                 product_name, unit_price, quantity, subtotal)
                        VALUES (%s, %s, %s, %s, %s, %s, %s, %s)
                        """,
                        (uuid.uuid4(), order_id, product["id"], sku, product["nombre"],
                         product["precio"], quantity, subtotal),
                    )
                if order["decision"]:
                    status, decider, comment = order["decision"]
                    orders_db.execute(
                        """
                        UPDATE orders
                           SET status = %s, decided_by = %s, decided_at = now(), decision_comment = %s
                         WHERE id = %s
                        """,
                        (status, users[decider]["id"], comment, order_id),
                    )
                print(f"Orden {order_id} cliente={order['customer']} total={total} "
                      f"estado={order['decision'][0] if order['decision'] else 'PENDIENTE'}")

    print(f"Seed de órdenes cargado: {len(ORDERS)} órdenes de ejemplo.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
