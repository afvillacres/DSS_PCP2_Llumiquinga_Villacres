# Evidencias de pruebas

Salida de las pruebas automatizadas ejecutadas con el stack levantado **desde una base
vacía** (`docker compose down -v` y luego `docker compose up --build -d`), sobre el código
de este repositorio.

| Archivo | Contenido | Resultado |
|---|---|---|
| `smoke-test.txt` | `scripts/smoke-test.ps1`: salud, login 2FA, pedidos, roles, escalada y pruebas directas en PostgreSQL | Todas las pruebas pasaron |
| `business-rules-test.txt` | `scripts/business-rules-test.ps1`: tampering de precios, multirrol, CRUD del operador y BD | Todas las pruebas complementarias pasaron |
| `security-principles-test.txt` | `scripts/security-principles-test.ps1`: mínimo privilegio en `order_db` y correlación `X-Request-Id` | 12/12 |
| `integrity-test.txt` | `scripts/integrity-test.ps1`: creación válida, rechazos (401/403/422/404) con estado de `order_db` verificado, restricciones directas y reversión de transacciones | 20/20 |
| `seed-ordenes.txt` | Salida del servicio `orders-seed` y las órdenes de ejemplo en `order_db` | 3 órdenes coherentes (total = suma de ítems) |
| `ejemplos-ordenes.txt` | Solicitudes y respuestas reales de Órdenes (201, 200, 422, 403, 401) | Coinciden con la matriz STRIDE |
| `contenedores.txt` | Estado de los contenedores tras levantar | Servicios `healthy`, seeds `Exited (0)` |

**Notas**
- En la máquina donde se generaron, los puertos 8000 y 8001 estaban reservados por
  Windows, por lo que Productos y Órdenes se publicaron en 18000 y 18001
  (`PRODUCTS_HOST_PORT` y `ORDERS_HOST_PORT`), sin cambiar el compose.
- Los hashes de contraseña que aparecen en los mensajes de error de PostgreSQL se
  muestran como `[hash-oculto]` (CWE-532).
- Las mismas pruebas se ejecutan automáticamente en GitHub Actions en cada push
  (pestaña **Actions**, artefacto `evidencias-pruebas`).
