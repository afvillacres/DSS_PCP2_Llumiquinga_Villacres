ROLE_ADMIN = "ADMIN"
ROLE_OPERATOR = "OPERADOR"
ROLE_CLIENT = "CLIENTE"

# Solo el cliente puede crear pedidos.
ORDER_CREATE_ROLES = (ROLE_CLIENT,)

# Solo el operador aprueba o rechaza pedidos.
ORDER_DECISION_ROLES = (ROLE_OPERATOR,)

# Lectura de pedidos: el cliente ve los propios; operador y admin ven todos.
ORDER_READ_ROLES = (
    ROLE_ADMIN,
    ROLE_OPERATOR,
    ROLE_CLIENT,
)

# Auditoría: administración y operación.
AUDIT_READ_ROLES = (
    ROLE_ADMIN,
    ROLE_OPERATOR,
)
