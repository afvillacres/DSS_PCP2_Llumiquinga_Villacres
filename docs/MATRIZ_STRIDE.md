# Modelado de amenazas STRIDE: microservicio de Órdenes (SecureShop)

Análisis escrito y en tablas, sin diagramas. Cada amenaza tiene un CWE con su
justificación, un control implementado, la evidencia en el código o en la base de
datos y la prueba que permite verificarlo.

**Convenciones de rutas**
- `ord/` = `orders-service-fast-api/app/`
- `usr/` = `ms-users-nestjs/src/`
- `scripts/` = pruebas automatizadas, ejecutadas en GitHub Actions en cada push

**Suites de prueba citadas**
- **SMOKE** = `scripts/smoke-test.ps1`
- **REGLAS** = `scripts/business-rules-test.ps1`
- **PRINC** = `scripts/security-principles-test.ps1`
- **INTEG** = `scripts/integrity-test.ps1` (verifica además el estado final de `order_db` tras cada rechazo)
- **MANUAL** = prueba reproducible descrita en la misma fila

---

## 1. Alcance

El microservicio de **Órdenes** permite a un CLIENTE crear pedidos con sus ítems, consultar sus pedidos y, a un OPERADOR, aprobarlos o rechazarlos. Valida la identidad del solicitante con **Usuarios** y la existencia y precio de cada producto con **Productos** antes de persistir en su base propia `order_db`.

- **Dentro del alcance:** la API de Órdenes, `order_db` (tablas, restricciones, triggers y cuentas), su comunicación con Usuarios y Productos, y el despliegue con `compose.yaml`.
- **Fuera del alcance:** la lógica interna de Usuarios y Productos (solo sus interfaces), el pago, el envío y el frontend.

## 2. Actores

| Actor | Tipo | Qué puede hacer en Órdenes | Nivel de confianza |
|---|---|---|---|
| CLIENTE | Persona autenticada (JWT + 2FA) | Crear pedidos propios, listar y ver solo los suyos | Bajo: toda entrada se valida |
| OPERADOR | Persona autenticada | Ver todos los pedidos, aprobar o rechazar los de otros, ver la auditoría | Medio: no puede decidir sus propios pedidos |
| ADMIN | Persona autenticada | Ver todos los pedidos y la auditoría; **no** crea ni decide pedidos | Medio: solo gestiona usuarios y roles |
| Usuario multirrol (p. ej. `cvega`, CLIENTE + OPERADOR) | Persona autenticada | Crea como CLIENTE y decide pedidos ajenos como OPERADOR | Medio: control explícito contra la autoaprobación |
| Microservicio de Usuarios | Servicio interno | Valida tokens y entrega los datos del cliente por la ruta interna | Verificado: clave interna y respuesta validada |
| Microservicio de Productos | Servicio interno | Entrega existencia, estado, stock y precio de cada producto | Verificado: respuesta validada |
| Atacante externo | Sin credenciales o con credenciales robadas | Intenta suplantar, manipular o abusar de la API | Nulo |

## 3. Activos

| Activo | Dónde vive | Propiedad que se protege |
|---|---|---|
| Pedidos (`orders`): cliente, estado, total, decisión | `order_db` | Integridad, confidencialidad (solo dueño y personal autorizado) |
| Ítems (`order_items`): producto, precio unitario histórico, cantidad, subtotal | `order_db` | Integridad (precio y subtotal inmutables) |
| Auditoría (`order_audit`) | `order_db` | Integridad y no repudio (append-only) |
| Credenciales de la BD (`order_user`, `orders_app`) | Variables de entorno del compose | Confidencialidad, mínimo privilegio |
| JWT de los usuarios | Cabecera `Authorization` | Confidencialidad, autenticidad |
| Clave interna `INTERNAL_API_KEY` | Variables de entorno | Confidencialidad |
| Disponibilidad de la API de Órdenes | Contenedor `orders-service` | Disponibilidad |

## 4. Puntos de entrada

| Punto de entrada | Método | Quién lo usa | Datos que recibe |
|---|---|---|---|
| `/api/v1/orders/` | POST | CLIENTE | `items[{product_id, quantity}]`, `observacion` |
| `/api/v1/orders/` | GET | Todos los roles | `page`, `limit` |
| `/api/v1/orders/{id}` | GET | Dueño, OPERADOR, ADMIN | `id` (UUID) |
| `/api/v1/orders/{id}/approve` | POST | OPERADOR | `comment` |
| `/api/v1/orders/{id}/reject` | POST | OPERADOR | `comment` (obligatorio) |
| `/api/v1/orders/audit` | GET | OPERADOR, ADMIN | — |
| `/health` | GET | Docker y monitoreo | — |
| Puerto 5432 de `orders-db` | TCP | Solo la red interna de Docker (no se publica al host) | SQL |

## 5. Dependencias

| Dependencia | Para qué la usa Órdenes | Si falla o responde mal |
|---|---|---|
| Usuarios `GET /api/v1/auth/me` | Verificar el JWT y obtener los roles actuales (leídos de `user_db`) | 401 si el token no es válido; 503 si no responde |
| Usuarios `GET /api/v1/internal/users/:id` (con `X-Internal-Api-Key`) | Confirmar que el cliente existe, está activo, verificó su correo y es CLIENTE | 403 si no cumple; 503 si no responde; 502 si la respuesta es inválida |
| Productos `GET /api/v1/products/:id` | Existencia, estado, stock y precio real de cada producto | 404 si no existe; 409 si está inactivo o sin stock; 503 si no responde; 502 si la respuesta es inválida |
| PostgreSQL `order_db` | Persistir pedidos, ítems y auditoría | La transacción se revierte completa |

## 6. Límites de confianza

| Límite | De → a | Control en el límite |
|---|---|---|
| L1 | Cliente (Internet) → API de Órdenes | JWT verificado en cada solicitud, RBAC por operación, DTO estricto (`extra=forbid`) |
| L2 | Órdenes → Usuarios | Clave interna en cabecera, comparación en tiempo constante, respuesta validada con Pydantic |
| L3 | Órdenes → Productos | Token del cliente reenviado y respuesta validada con Pydantic; el precio solo sale de aquí |
| L4 | Órdenes → `order_db` | Cuenta limitada `orders_app` (sin DELETE, TRUNCATE ni DDL) más CHECK y triggers |
| L5 | Red Docker → host | Las bases no publican puertos; solo se exponen las APIs |

---

## 7. Matriz STRIDE

| ID | Categoría STRIDE | Activo u operación | Escenario e impacto | CWE y justificación | Control de mitigación | Evidencia de implementación | Prueba y resultado esperado |
|---|---|---|---|---|---|---|---|
| S-01 | Spoofing | Crear pedido (`POST /orders/`) | Un atacante con la contraseña de un cliente obtenida por fuerza bruta inicia sesión y compra a su nombre. Impacto: pedidos fraudulentos | **CWE-307** (restricción insuficiente de intentos): sin límite, la fuerza bruta acaba adivinando la contraseña | Login en 2 pasos con código 2FA al correo, límite de 5 intentos por minuto y máximo de intentos por código; contraseñas con Argon2id | `usr/auth/auth.controller.ts` (`@Throttle` 5/min), `usr/auth/auth.service.ts` (2FA, `maxAttempts` → 429) | SMOKE «Login 2FA cliente (mgomez)» → 200 solo tras el código. MANUAL: código 2FA incorrecto repetido → 400/401 y luego **429** |
| S-02 | Spoofing | Todas las operaciones protegidas | Un token robado o de una sesión cerrada se reutiliza. Impacto: actuar como otro usuario | **CWE-294** (evasión por captura y repetición): un token que no se revoca puede repetirse | JWT de 15 min con `tokenVersion`; el logout invalida los tokens previos; Órdenes valida cada solicitud contra `/auth/me` | `usr/auth/strategies/jwt.strategy/jwt.strategy.ts`, `ord/security/dependencies.py`, `ord/clients/user_service.py` | MANUAL (README §12.E.7): logout y reutilizar el token → **401** |
| S-03 | Spoofing | Crear pedido | El cliente envía otro `customer_id` o un correo ajeno para crear un pedido a nombre de otro. Impacto: pedidos atribuidos a terceros | **CWE-290** (evasión de autenticación por suplantación): si el dueño se toma del cuerpo, se puede suplantar | El dueño se toma **solo** del token verificado y se reconfirma con la ruta interna (id, activo, correo verificado, rol CLIENTE). El DTO rechaza campos extra | `ord/api/v1/endpoints/orders.py` (`create_order_endpoint`: `internal_user.id != current_user.userId` → 403), `ord/schemas/order.py` (`extra="forbid"`) | REGLAS «DTO rechaza total enviado por el cliente (422)»; SMOKE «Cliente crea pedido…» con el dueño del token |
| S-04 | Spoofing | Ruta interna de Usuarios | Un proceso que no es Órdenes consulta datos de clientes en `/internal/users/:id`. Impacto: fuga de datos y suplantación de servicio | **CWE-306** (falta de autenticación en función crítica): una ruta interna abierta entrega datos sensibles | Clave `X-Internal-Api-Key` obligatoria, comparada en tiempo constante | `usr/internal/internal.module.ts` (`timingSafeEqual`), `ord/clients/user_service.py` | MANUAL verificado: `GET :3001/api/v1/internal/users/<id>` sin la clave → **401** «Clave interna inválida» (`evidencias/ejemplos-ordenes.txt`) |
| T-01 | Tampering | Precio y total del pedido | El cliente envía `unit_price`, `subtotal` o `total` alterados. Impacto: pérdida económica | **CWE-602** (seguridad aplicada solo en el cliente): confiar en importes del cliente permite fijarlos | El DTO solo acepta `product_id` y `quantity`; el precio se copia de Productos; total con `Decimal`; CHECK `subtotal = ROUND(unit_price*quantity,2)` y total = suma | `ord/schemas/order.py`, `ord/api/v1/endpoints/orders.py`, `ord/models/order.py` (`chk_order_items_subtotal`), `ord/db/hardening.py` (consistencia del total) | REGLAS «DTO rechaza unit_price enviado por el cliente (422)» y «Precio/total copiados del catalogo»; INTEG «Precio enviado por el cliente (unit_price) → 422; BD sin cambios» |
| T-02 | Tampering | Pedido ya registrado (cliente, total) | Con acceso a la BD se cambia el total o el cliente de un pedido. Impacto: fraude e inconsistencia | **CWE-471** (modificación de datos que se asumen inmutables): si la BD no protege esos campos, se alteran fuera de la app | Trigger `trg_orders_guard_update`: cliente, correo, rol y total inmutables; pedido decidido inmutable | `ord/db/hardening.py` (`secure_shop_orders_guard_update`) | SMOKE «BD: total del pedido es inmutable»; REGLAS «BD: customer_id del pedido es inmutable» → error de PostgreSQL |
| T-03 | Tampering | Ítems del pedido | Se modifica el precio o la cantidad de un ítem después de crear o decidir el pedido. Impacto: precio histórico falso | **CWE-471**: el precio unitario debe ser histórico e inmutable | Trigger `trg_order_items_guard`; la cuenta `orders_app` no tiene UPDATE en `order_items` | `ord/db/hardening.py`, `ord/db/least_privilege.py` | SMOKE «BD: items de pedido aprobado son inmutables»; REGLAS «BD: precio de item pendiente es inmutable»; PRINC «orders_app NO puede modificar ítems» |
| T-04 | Tampering | Consultas a `order_db` | Inyección SQL en el id del pedido o en los filtros. Impacto: leer o alterar pedidos | **CWE-89** (inyección SQL): concatenar la entrada en SQL permite cambiar la consulta | ORM de SQLAlchemy con parámetros enlazados; `order_id` tipado como UUID; `page` y `limit` como enteros validados | `ord/crud/order.py` (`select(...).where(...)`), `ord/api/v1/endpoints/orders.py` | MANUAL verificado: `GET /api/v1/orders/1' OR '1'='1` → **422** `uuid_parsing` (`evidencias/ejemplos-ordenes.txt`) |
| R-01 | Repudiation | Creación de pedido | El cliente niega haber creado un pedido. Impacto: disputas sin evidencia | **CWE-778** (registro insuficiente): sin un evento atribuible no hay prueba | Trigger de auditoría que registra cada alta con pedido, cliente y fecha; logs JSON con `X-Request-Id` | `ord/db/hardening.py` (`secure_shop_order_audit_orders`), `ord/core/request_context.py` | PRINC «El request_id queda registrado en el log estructurado de Órdenes»; consulta de `order_audit` (README §8.3) |
| R-02 | Repudiation | Aprobación o rechazo | Un operador niega haber decidido un pedido. Impacto: responsabilidad indeterminada | **CWE-778**: sin el autor de la decisión no hay atribución | `decided_by`, `decided_at` y `decision_comment` obligatorios por CHECK; auditoría del UPDATE | `ord/models/order.py` (`chk_orders_decision_consistency`), `ord/crud/order.py` (`decide_order`) | SMOKE «Operador aprueba el pedido…»; el seed deja pedidos APROBADA/RECHAZADA con `decided_by` |
| R-03 | Repudiation | Auditoría de pedidos | Alguien borra o vacía la auditoría para ocultar acciones. Impacto: pérdida de trazabilidad | **CWE-732** (permisos incorrectos en recurso crítico): si la cuenta de la app puede borrar evidencia, la evidencia no es confiable | Auditoría append-only (triggers que bloquean UPDATE, DELETE y TRUNCATE); `orders_app` sin DELETE ni TRUNCATE | `ord/db/hardening.py` (`trg_order_audit_immutable`, `trg_order_audit_truncate`), `ord/db/least_privilege.py` | SMOKE «BD: auditoria de pedidos es append-only»; REGLAS «BD: TRUNCATE de auditoria de pedidos prohibido»; PRINC «orders_app NO puede vaciar la auditoría» |
| I-01 | Information Disclosure | Consulta de pedidos | Un cliente pide el id de un pedido ajeno o lista todos (IDOR). Impacto: fuga de datos personales y comerciales | **CWE-639** (autorización evadida con clave controlada por el usuario): conocer el id no debe bastar | Comprobación de dueño en cada consulta (403); el listado del CLIENTE se filtra por su id | `ord/api/v1/endpoints/orders.py` (`get_order_endpoint`, `list_orders_endpoint`) | REGLAS «Cliente solo lista sus propios pedidos»; MANUAL verificado: GET de un pedido de `cvega` con token de `mgomez` → **403** (`evidencias/ejemplos-ordenes.txt`) |
| I-02 | Information Disclosure | Datos de usuarios | Un OPERADOR o CLIENTE consulta usuarios, correos o la auditoría de Usuarios. Impacto: exposición de datos personales | **CWE-359** (exposición de información personal privada): roles sin acceso no deben ver datos de otras personas | Endpoints de usuarios, roles y auditoría con `@Roles('ADMIN')`; Órdenes solo pide a Usuarios lo mínimo, por la ruta interna | `usr/users/users.controller.ts`, `usr/internal/internal.module.ts` | SMOKE «Operador NO puede listar usuarios (403)», «Cliente NO puede listar usuarios (403)», «Operador NO puede consultar la auditoria de usuarios (403)» |
| I-03 | Information Disclosure | Logs y evidencias | Tokens, contraseñas o hashes quedan en logs o en las evidencias publicadas. Impacto: robo de sesiones | **CWE-532** (información sensible en logs): lo que se registra puede leerlo otra persona | Log JSON con lista cerrada de campos (sin cabeceras, cuerpos ni query string); las pruebas ocultan los hashes Argon2 en su salida | `ord/core/request_context.py`, `scripts/smoke-test.ps1` y `scripts/business-rules-test.ps1` (`[hash-oculto]`) | PRINC «Los logs NO contienen el token enviado»; carpeta `evidencias/` sin hashes |
| D-01 | Denial of Service | Login y 2FA | Ráfagas de intentos de login o de códigos 2FA saturan el servicio. Impacto: indisponibilidad del acceso | **CWE-799** (control insuficiente de frecuencia): sin límite, cualquiera agota los recursos | Throttler de 5 logins por minuto por IP; máximo de intentos por código 2FA | `usr/auth/auth.controller.ts`, `usr/auth/auth.service.ts` | MANUAL: más de 5 logins en un minuto → **429** (los scripts esperan 65 s por este control) |
| D-02 | Denial of Service | Listado de pedidos | Se piden millones de filas con `limit` enorme. Impacto: memoria y CPU agotadas | **CWE-770** (asignación de recursos sin límites): un listado sin tope crece sin control | `limit` entre 1 y 100 y `page` ≥ 1 | `ord/api/v1/endpoints/orders.py` (`Query(20, ge=1, le=100)`) | MANUAL verificado: `GET /api/v1/orders/?limit=100000` → **422** `less_than_equal` (`evidencias/ejemplos-ordenes.txt`) |
| D-03 | Denial of Service | Crear pedido | Un pedido con miles de líneas o cantidades gigantes. Impacto: consumo excesivo y datos absurdos | **CWE-1284** (validación incorrecta de cantidades): sin límites, la entrada fuerza trabajo y datos inválidos | 1 a 50 ítems y `quantity` de 1 a 1000 en el DTO, también con CHECK en la BD | `ord/schemas/order.py`, `ord/models/order.py` (`chk_order_items_quantity`) | MANUAL verificado: `quantity: 0` → **422** `greater_than_equal` (`evidencias/ejemplos-ordenes.txt`); INSERT directo con cantidad 0 → error CHECK `chk_order_items_quantity` |
| D-04 | Denial of Service | Llamadas a Usuarios y Productos | Una dependencia lenta deja a Órdenes esperando indefinidamente. Impacto: caída en cascada | **CWE-400** (consumo descontrolado de recursos): esperas sin límite agotan las conexiones | Timeouts de httpx (3 s; conexión 2 s); error 503 acotado; pool de BD acotado | `ord/main.py` (`httpx.Timeout`), `ord/clients/*.py` (`TimeoutException` → 503), `ord/db/session.py` | MANUAL: `docker compose stop products-service` y crear pedido → **503** sin pedido creado |
| E-01 | Elevation of Privilege | Crear pedido | Un ADMIN crea pedidos para autocomprarse o exonerarse. Impacto: abuso de privilegios | **CWE-285** (autorización incorrecta): un rol administrativo no debe operar como comprador | Solo CLIENTE crea (`ORDER_CREATE_ROLES`); CHECK `customer_role = 'CLIENTE'` en la BD | `ord/security/roles.py`, `ord/models/order.py` (`chk_orders_customer_role`) | SMOKE «Administrador NO puede crear pedidos (403)», «BD: customer_role ADMIN prohibido»; INTEG «ADMIN crea pedido → 403; BD sin cambios» |
| E-02 | Elevation of Privilege | Aprobar o rechazar | Un CLIENTE o un ADMIN aprueban pedidos. Impacto: pedidos aprobados sin control | **CWE-862** (falta de autorización): una operación sin verificación de rol queda abierta | Solo OPERADOR decide (`ORDER_DECISION_ROLES`) | `ord/security/roles.py`, `ord/api/v1/endpoints/orders.py` | SMOKE «Cliente NO puede aprobar pedidos (403)», «Administrador NO puede aprobar pedidos (403)»; INTEG «CLIENTE aprueba un pedido → 403; el pedido sigue PENDIENTE» |
| E-03 | Elevation of Privilege | Usuario multirrol | Un usuario CLIENTE + OPERADOR aprueba su propio pedido. Impacto: autoaprobación | **CWE-863** (autorización incorrecta): tener el rol no basta; la regla depende de la relación con el recurso | Verificación `customer_id == current_user` → 403; CHECK `chk_orders_no_self_approval` y trigger | `ord/api/v1/endpoints/orders.py`, `ord/models/order.py`, `ord/db/hardening.py` | REGLAS «Multirol NO puede aprobar su propio pedido (403)», «Otro operador si puede aprobar el pedido del multirol»; SMOKE «BD: cliente no puede autoaprobar su pedido» |
| E-04 | Elevation of Privilege | Asignación de roles | Un ADMIN se asigna CLIENTE para comprar, o promueve un cliente a ADMIN. Impacto: escalada de privilegios | **CWE-269** (gestión incorrecta de privilegios): sin reglas sobre quién recibe qué rol, los roles se combinan de forma peligrosa | Reglas en el servicio y trigger `trg_guard_user_roles` en `user_db` | `usr/user-roles/user-roles.service.ts`, `usr/database/security-hardening.service.ts` | SMOKE «Admin NO puede auto-asignarse CLIENTE (403)», «Admin NO puede promover un cliente a ADMIN (403)», «BD: ADMIN no puede adquirir rol CLIENTE» |
| E-05 | Elevation of Privilege | Cuenta de BD de Órdenes | Si se roba la credencial con la que corre el servicio, se borran tablas o se desactivan triggers. Impacto: control total de los datos | **CWE-250** (ejecución con privilegios innecesarios): la cuenta dueña puede todo, la app no lo necesita | El servicio atiende con `orders_app` (SELECT/INSERT/UPDATE mínimos, sin DELETE, TRUNCATE ni DDL); la cuenta dueña solo prepara el esquema | `ord/db/least_privilege.py`, `ord/db/session.py`, `compose.yaml` (`DB_APP_USER`) | PRINC «orders_app NO puede borrar tablas (DROP)», «… crear tablas», «… desactivar triggers», «order-service atiende con la cuenta orders_app» |

**Total: 23 amenazas** (Spoofing 4, Tampering 4, Repudio 3, Divulgación 3, DoS 4, Elevación 5).

## 8. Controles compartidos entre amenazas

| Control | Amenazas que cubre | Por qué aplica a cada una |
|---|---|---|
| DTO estricto (`extra="forbid"`) | S-03, T-01, D-03 | Impide enviar dueño (S-03) o importes (T-01) y limita la forma del pedido (D-03) |
| Auditoría append-only | R-01, R-02, R-03 | Registra quién creó (R-01) y quién decidió (R-02), y no puede borrarse (R-03) |
| Transacción única con ROLLBACK y triggers diferidos | T-01, T-02, D-03 | Un pedido nunca queda a medias: si un ítem, el total o la ausencia de ítems fallan, se revierte todo (INTEG «Reversión de transacciones») |
| Cuenta `orders_app` | T-03, R-03, E-05 | Sin UPDATE en ítems (T-03), sin DELETE/TRUNCATE en auditoría (R-03), sin DDL (E-05) |
| Roles leídos de la BD en cada solicitud | S-02, E-01, E-02, E-03 | Un rol retirado o un token revocado dejan de servir al instante |

## 9. Principios de seguridad

| Principio | Aplicación |
|---|---|
| **Zero Trust** | Cada solicitud protegida se verifica (JWT y roles actuales), se comprueba el acceso a la orden concreta y se validan las respuestas de Usuarios y Productos antes de usarlas (L1–L3) |
| **Mínimo privilegio** | Roles con operaciones separadas y cuenta `orders_app` con solo los permisos necesarios (E-05) |
| **Defensa en profundidad** | Las mismas reglas están en el backend y en PostgreSQL (CHECK y triggers); auditoría y correlación por `X-Request-Id` |
| **Shift Left** | `.github/workflows/pruebas-seguridad.yml` ejecuta SMOKE, REGLAS y PRINC en cada push y pull request y publica las evidencias |

## 10. Riesgos residuales

| Riesgo | Motivo |
|---|---|
| Comunicación interna sin TLS | Los servicios hablan por HTTP dentro de la red de Docker; se mitiga con red interna y BD no publicadas |
| Clave interna compartida | Una sola `INTERNAL_API_KEY` para la ruta interna; si se filtra, hay que rotarla |
| Stock no reservado | Órdenes verifica el stock pero no lo descuenta; dos pedidos simultáneos podrían superar el stock |
| Contraseñas por defecto en `compose.yaml` | Son valores de demostración (`...Change.This.Password`); en producción se definen en `.env` |
