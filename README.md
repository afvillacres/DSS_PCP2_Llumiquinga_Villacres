# SecureShop - Parcial 2

Ecosistema de tres microservicios con bases de datos independientes, autenticacion
con 2FA por correo, multiples roles, control de escalada de privilegios y defensa
en profundidad a nivel de PostgreSQL.

| Componente | Tecnologia | Puerto host | Base de datos |
| --- | --- | --- | --- |
| Usuarios | NestJS 12 + TypeORM | `3001` | `user_db` (PostgreSQL 16) |
| Productos | FastAPI + SQLAlchemy | `8000` | `product_db` (PostgreSQL 16) |
| Ordenes (nuevo) | FastAPI + SQLAlchemy | `8001` | `order_db` (PostgreSQL 16) |

Todo se levanta con **un unico** `compose.yaml` en la raiz. No requiere
archivos `.env` ni configuracion local: todos los valores tienen defaults
portables dentro del compose.

## Integrantes y aportes

| Integrante | Aportes |
| --- | --- |
| **Alexander Villacres** (`afvillacres`) | Integracion de los microservicios de Usuarios y Productos; microservicio de Ordenes (creacion, consulta, aprobacion/rechazo, validacion de usuario y productos); 2FA por correo y registro con correos reales; reglas de roles y anti-escalada; restricciones y triggers de PostgreSQL; scripts `smoke-test.ps1`, `business-rules-test.ps1`, `login.ps1` y coleccion Postman. |
| **Ariel Llumiquinga** (`arielll669`) | Principios de seguridad: cuenta de BD de minimo privilegio para Ordenes, correlacion `X-Request-Id` sin secretos en logs y Shift Left con GitHub Actions; `security-principles-test.ps1`; correccion del build (`image already exists`); seed de ordenes de ejemplo; `compose.yaml`; matriz STRIDE (`docs/MATRIZ_STRIDE.md`); evidencias y documentacion de ejecucion. |

## Documentos de la entrega

| Documento | Contenido |
| --- | --- |
| [`docs/MATRIZ_STRIDE.md`](docs/MATRIZ_STRIDE.md) | Analisis (alcance, actores, activos, puntos de entrada, dependencias, limites de confianza) y matriz STRIDE de 23 amenazas con CWE justificado, control, evidencia y prueba |
| [`evidencias/`](evidencias/) | Salida de las pruebas automatizadas, seed de ordenes y ejemplos reales de solicitudes y respuestas |
| `.github/workflows/pruebas-seguridad.yml` | Pruebas automaticas en cada push (pestana **Actions**) |

---

## 1. Arquitectura

```text
                         +----------------------+
                         |   Cliente / Postman  |
                         +----------+-----------+
                                    |
          +-------------------------+-------------------------+
          |                         |                         |
          v                         v                         v
 +------------------+     +-------------------+     +-------------------+
 |  users-service   |     | products-service  |     |  orders-service   |
 |  NestJS :3001    |     | FastAPI :8000     |     |  FastAPI :8001    |
 +--------+---------+     +---------+---------+     +---------+---------+
          |                         |                         |
          v                         v                         v
    +-----------+             +------------+            +------------+
    |  user_db  |             | product_db |            |  order_db  |
    +-----------+             +------------+            +------------+

 orders-service --> users-service     (valida cliente + 2FA/estado con API interna)
 orders-service --> products-service  (valida producto y copia precio real)
```

Separacion estricta:

- **Usuarios** solo registra usuarios, gestiona roles y asigna roles.
- **Productos** solo gestiona el catalogo.
- **Ordenes** no tiene FK contra las otras bases: valida por API antes de
  persistir y guarda una copia historica del cliente y del producto.

### Validacion cruzada antes de crear un pedido

1. El JWT se valida contra `GET /api/v1/auth/me` del servicio de Usuarios.
2. El cliente se valida contra `GET /api/v1/internal/users/:id`, protegido con
   `X-Internal-Api-Key` (comparacion en tiempo constante).
3. Cada producto se valida contra `GET /api/v1/products/:id` del servicio de
   Productos, usando el token del propio cliente.
4. El precio, SKU y nombre se **copian desde Productos**; nunca se aceptan del
   cuerpo enviado por el cliente.
5. Solo despues se persiste el pedido en `order_db`.

---

## 2. Ejecucion (un solo compose)

Requisito: Docker Desktop iniciado.

```powershell
# Desde la raiz del repositorio
docker compose up --build -d

# Ver estado y salud
docker compose ps

# Ver logs
docker compose logs -f users-service
```

Servicios disponibles:

- Usuarios: <http://localhost:3001/api/v1/health> - Swagger: <http://localhost:3001/docs>
- Productos: <http://localhost:8000/health> - Swagger: <http://localhost:8000/docs>
- Ordenes: <http://localhost:8001/health> - Swagger: <http://localhost:8001/docs>

Detener:

```powershell
docker compose down
```

Reiniciar desde cero (borra datos y vuelve a sembrar):

```powershell
docker compose down -v
docker compose up --build -d
```

> No hace falta crear `.env`. Si desea cambiar secretos o el modo de correo,
> copie `.env.example` a `.env` y ejecute de nuevo. `docker compose` funciona
> igual sin ese archivo.

### Seeds: orden de ejecucion desde una base vacia

`docker compose up --build -d` ejecuta todo en este orden, sin pasos manuales:

| # | Servicio | Que carga | Depende de |
| --- | --- | --- | --- |
| 1 | `users-db`, `products-db`, `orders-db` | Bases vacias | — |
| 2 | `users-seed` (job) | Roles `ADMIN`, `OPERADOR`, `CLIENTE` y los 5 usuarios de demostracion | `users-db` sano |
| 3 | `users-service` | API de Usuarios | `users-seed` terminado |
| 4 | `products-service` | Categorias y 5 productos (`PROD-001`…`PROD-005`) al arrancar (`ENABLE_SEED=true`) | `products-db` y `users-service` sanos |
| 5 | `orders-service` | Tablas, restricciones, triggers y la cuenta limitada `orders_app` | `orders-db`, `users-service` y `products-service` sanos |
| 6 | `orders-seed` (job) | 3 ordenes de ejemplo coherentes: `mgomez` PENDIENTE (PROD-002 x2, PROD-003 x1), `lcastro` APROBADA por `amendoza` (PROD-004 x1, PROD-005 x2) y `cvega` RECHAZADA por `amendoza` (PROD-001 x1) | `users-seed` terminado y `orders-service` sano |

`orders-seed` lee los ids reales de usuarios y productos y copia el precio del
catalogo, por eso los datos son coherentes entre servicios. Es idempotente: si ya
existen ordenes `[SEED]`, no las duplica. Para ejecutarlo de nuevo a mano:

```powershell
docker compose run --rm orders-seed
```

Verificar las ordenes sembradas:

```powershell
docker compose exec -T orders-db psql -U order_user -d order_db -c "SELECT customer_email, status, total FROM orders WHERE observacion LIKE '[SEED]%';"
```

> Las contrasenas que aparecen en `compose.yaml` y `.env.example`
> (`...Change.This.Password`) son **solo de demostracion**. En un despliegue real
> se definen en un `.env` que no se sube al repositorio (ya esta en `.gitignore`).

### Puertos y bases de datos

Las bases **no** publican puerto al host; se accede por `docker compose exec`:

```powershell
docker compose exec -T users-db    psql -U user_app      -d user_db
docker compose exec -T products-db psql -U product_user  -d product_db
docker compose exec -T orders-db   psql -U order_user    -d order_db
```

Si `3001`, `8000` u `8001` ya estan ocupados en el host, cambie solo el puerto
publicado sin tocar el compose:

```powershell
$env:ORDERS_HOST_PORT = '8101'
docker compose up --build -d
./scripts/smoke-test.ps1 -BaseUrlOrders http://localhost:8101
```

Tambien puede fijarlo en `.env` (variables `USERS_HOST_PORT`,
`PRODUCTS_HOST_PORT`, `ORDERS_HOST_PORT`).

Credenciales por defecto (definidas en `compose.yaml`):

| Base | Usuario | Password |
| --- | --- | --- |
| `user_db` | `user_app` | `User_DB_2026.Change.This.Password` |
| `product_db` | `product_user` | `Product_DB_2026.Change.This.Password` |
| `order_db` | `order_user` | `Order_DB_2026.Change.This.Password` |
| `order_db` (cuenta de ejecución de Órdenes) | `orders_app` | `Orders_App_2026.Change.This.Password` |

> `order_user` es la **cuenta dueña**: solo crea el esquema, los triggers y la cuenta
> `orders_app` al arrancar. El servicio atiende las peticiones con `orders_app`
> (mínimo privilegio, ver sección 10.1).

---

## 3. Cuentas de demostracion

Password para todas: `ClaveSegura2026!`

| Usuario | Roles | Email semilla |
| --- | --- | --- |
| `jperez` | `ADMIN` | `jperez@example.com` |
| `mgomez` | `CLIENTE` | `mgomez@example.com` |
| `cvega` | `CLIENTE` + `OPERADOR` | `cvega@example.com` |
| `amendoza` | `OPERADOR` | `amendoza@example.com` |
| `lcastro` | `CLIENTE` | `lcastro@example.com` |

Los correos `@example.com` son **fixtures de demostracion** marcados como
verificados para poder iniciar sesion sin buzon. El registro publico **bloquea**
`example.com` y otros dominios desechables; un usuario nuevo debe usar un correo
real con registros MX y verificar el codigo.

---

## 4. Login con 2FA (flujo obligatorio)

El login tiene dos pasos. El JWT **no** se emite en el paso 1.

```text
POST /api/v1/auth/login          -> 202 { challengeId, expiresAt, emailHint }
   (el codigo de 6 digitos se envia al correo)
POST /api/v1/auth/2fa/verify     -> 200 { accessToken, user: { id, username, email, roles } }
```

### Modo local (por defecto): `MAIL_MODE=console`

El codigo se imprime en los logs del contenedor:

```powershell
docker compose logs users-service | Select-String "codigo=" | Select-Object -Last 5
```

### Script auxiliar

`scripts/login.ps1` hace los dos pasos y lee el codigo de los logs:

```powershell
$clientToken    = ./scripts/login.ps1 -Identifier mgomez   -Password 'ClaveSegura2026!'
$operatorToken  = ./scripts/login.ps1 -Identifier amendoza -Password 'ClaveSegura2026!'
$adminToken     = ./scripts/login.ps1 -Identifier jperez   -Password 'ClaveSegura2026!'
$multiToken     = ./scripts/login.ps1 -Identifier cvega    -Password 'ClaveSegura2026!'

$clientToken
```

> El script escribe el codigo en la consola y el token en stdout. No use
> `Write-Host` para capturar el token; asigne el resultado como se muestra.

> Si PowerShell bloquea los `.ps1` por politica de ejecucion, ejecute:
> `powershell -ExecutionPolicy Bypass -File .\scripts\login.ps1 -Identifier mgomez -Password 'ClaveSegura2026!'`

### Envio real de correo: `MAIL_MODE=api`

Cree un `.env` en la raiz (puede partir de `.env.example`) con un proveedor
compatible con Resend:

```dotenv
MAIL_MODE=api
MAIL_FROM=SecureShop <no-reply@su-dominio-verificado.com>
EMAIL_API_URL=https://api.resend.com/emails
EMAIL_API_KEY=re_xxxxxxxxxxxxxxxxxxxxxxxx
EMAIL_REQUIRE_MX=true
```

Luego:

```powershell
docker compose up -d users-service
```

El codigo viaja al buzon real. El endpoint y el flujo son exactamente los
mismos; solo cambia el transporte del correo.

### Google (opcional)

Con `GOOGLE_CLIENT_ID` configurado:

```text
POST /api/v1/auth/google { "idToken": "..." } -> 202 { challengeId }
```

Google demuestra el correo, pero SecureShop **sigue exigiendo** el codigo 2FA
enviado al buzon. El usuario debe existir previamente en SecureShop.

---

## 5. Matriz de permisos

| Accion | ADMIN | OPERADOR | CLIENTE |
| --- | --- | --- | --- |
| Registrar/gestionar usuarios y roles | Si | **No (403)** | **No (403)** |
| Consultar auditoria de usuarios | Si | **No (403)** | **No (403)** |
| Listar/consultar productos | Si | Si | Si |
| Crear/actualizar/eliminar productos | **No (403)** | Si | **No (403)** |
| Crear pedidos | **No (403)** | **No (403)** | Si |
| Listar pedidos | Todos | Todos | Solo los propios |
| Aprobar/rechazar pedidos | **No (403)** | Si | **No (403)** |
| Consultar auditoria de pedidos | Si | Si | **No (403)** |
| Aprobar su propio pedido | No aplica | **No (403)** | **No (403)** |

Nota: un usuario multirrol como `cvega` puede crear pedidos (tiene `CLIENTE`)
y aprobar pedidos de otros (tiene `OPERADOR`), pero no aprobar los propios.

---

## 6. Endpoints principales

### Usuarios (`http://localhost:3001`)

| Metodo | Ruta | Rol |
| --- | --- | --- |
| POST | `/api/v1/auth/register` | Publico |
| POST | `/api/v1/auth/verify-email` | Publico |
| POST | `/api/v1/auth/login` | Publico |
| POST | `/api/v1/auth/2fa/verify` | Publico |
| POST | `/api/v1/auth/2fa/resend` | Publico |
| POST | `/api/v1/auth/google` | Publico |
| GET | `/api/v1/auth/me` | Autenticado |
| POST | `/api/v1/auth/logout` | Autenticado |
| GET/POST/PATCH/DELETE | `/api/v1/users...` | ADMIN |
| GET/POST/PATCH/DELETE | `/api/v1/roles...` | ADMIN |
| POST/DELETE | `/api/v1/user-roles...` | ADMIN |
| GET | `/api/v1/audit` | ADMIN |
| GET | `/api/v1/internal/users/:id` | `X-Internal-Api-Key` |

### Productos (`http://localhost:8000`)

| Metodo | Ruta | Rol |
| --- | --- | --- |
| GET | `/api/v1/products/` y `/api/v1/products/{id}` | ADMIN, OPERADOR, CLIENTE |
| POST | `/api/v1/products/` | OPERADOR |
| PATCH | `/api/v1/products/{id}` | OPERADOR |
| DELETE | `/api/v1/products/{id}` | OPERADOR (borrado logico) |

### Ordenes (`http://localhost:8001`)

| Metodo | Ruta | Rol |
| --- | --- | --- |
| POST | `/api/v1/orders/` | CLIENTE |
| GET | `/api/v1/orders/` | ADMIN, OPERADOR (todos); CLIENTE (propios) |
| GET | `/api/v1/orders/{id}` | ADMIN, OPERADOR o dueno |
| POST | `/api/v1/orders/{id}/approve` | OPERADOR |
| POST | `/api/v1/orders/{id}/reject` | OPERADOR |
| GET | `/api/v1/orders/audit` | ADMIN, OPERADOR |

El cuerpo de creacion solo acepta `product_id` y `quantity`:

```json
{
  "items": [
    { "product_id": "UUID-DEL-PRODUCTO", "quantity": 2 }
  ],
  "observacion": "Pedido de prueba"
}
```

Enviar `unit_price`, `subtotal` o `total` produce **422**: el servidor copia el
precio desde Productos.

#### Ejemplos reales de respuesta

`POST /api/v1/orders/` como CLIENTE → **201**

```json
{
  "id": "a61d48f9-2af9-47cf-907d-09f3640bc833",
  "customer_id": "cb614fc0-c24d-4d86-beb0-3a3064958704",
  "customer_email": "mgomez@example.com",
  "customer_role": "CLIENTE",
  "status": "PENDIENTE",
  "total": "51.80",
  "currency": "USD",
  "observacion": "Pedido de ejemplo",
  "decision_comment": null,
  "decided_by": null,
  "decided_at": null,
  "items": [
    {
      "product_sku": "PROD-002",
      "product_name": "Mouse Inalambrico",
      "unit_price": "25.90",
      "quantity": 2,
      "subtotal": "51.80"
    }
  ]
}
```

| Solicitud | Respuesta esperada |
| --- | --- |
| Cuerpo con `unit_price` | **422** `{"detail":[{"type":"extra_forbidden","loc":["body","items",0,"unit_price"],...}]}` |
| `quantity: 0` | **422** `greater_than_equal` (minimo 1) |
| ADMIN crea un pedido | **403** `{"detail":"No posee los roles requeridos para realizar esta operación"}` |
| CLIENTE consulta un pedido ajeno | **403** `{"detail":"Solo puede consultar sus propios pedidos"}` |
| `GET /api/v1/orders/?limit=100000` | **422** `less_than_equal` (maximo 100) |
| `GET /api/v1/orders/1' OR '1'='1` | **422** `uuid_parsing` |
| Ruta interna de Usuarios sin `X-Internal-Api-Key` | **401** `"Clave interna inválida"` |

Salida completa en [`evidencias/ejemplos-ordenes.txt`](evidencias/ejemplos-ordenes.txt).

---

## 7. Requisito -> implementacion -> prueba

### 7.1 Microservicio de Ordenes con validacion de existencia

Implementacion:

- Servicio nuevo en `orders-service-fast-api/`.
- Cliente de Usuarios: `app/clients/user_service.py`
  (`/api/v1/auth/me` y `/api/v1/internal/users/:id`).
- Cliente de Productos: `app/clients/product_service.py`
  (`/api/v1/products/:id`).
- Creacion: `app/api/v1/endpoints/orders.py` (`create_order_endpoint`).
- Persistencia: `app/crud/order.py`.

Prueba:

1. Levante el stack.
2. Obtenga un token de cliente y un producto real (ver seccion 8).
3. Cree un pedido valido -> `201`, estado `PENDIENTE`, total positivo.
4. Intente crear un pedido con un `product_id` inexistente -> `404`
   ("El producto no existe...").
5. Intente crear un pedido con un cliente inexistente/debaja del servicio de
   Usuarios -> el servicio responde `404/403` y no persiste nada.

### 7.2 Multiples roles por usuario

Implementacion:

- Tabla puente `user_roles` (muchos a muchos) en `user_db`.
- El JWT **no** contiene roles: se leen de PostgreSQL en cada peticion
  (`jwt.strategy.ts`).
- `AuthService.issueAccessToken` devuelve todos los roles activos.
- Trigger `trg_guard_user_roles` refuerza las reglas en la base.

Prueba:

```powershell
$me = Invoke-RestMethod -Uri http://localhost:3001/api/v1/auth/me `
  -Headers @{ Authorization = "Bearer $multiToken" }
$me.roles   # CLIENTE y OPERADOR
```

Ademas:

- Con `cvega`, cree un pedido (funciona por `CLIENTE`).
- Con `cvega`, apruebe un pedido de `mgomez` (funciona por `OPERADOR`).
- Con `cvega`, intente aprobar **su propio** pedido -> `403`.

### 7.3 2FA y correos reales

Implementacion:

- `auth_challenges` guarda un hash argon2id del codigo, TTL y maximo de intentos.
- El JWT solo se emite en `/auth/2fa/verify`.
- Registro publico: `registerSelf` fuerza el rol `CLIENTE`.
- Validacion de dominio: `src/common/validation/email-domain.ts`
  (blocklist + registros MX con timeout).
- `AuthChallenge` impide reutilizar codigos y limita intentos.
- Google login sigue exigiendo 2FA.

Pruebas:

1. **Correo falso**: `POST /api/v1/auth/register` con
   `atacante@example.com` -> `400`.
   Tambien se rechazan dominios sin MX reales.
2. **Correo real**:
   1. Registre `POST /api/v1/auth/register` con un Gmail/Outlook real.
   2. Reciba el codigo (buzon real con `MAIL_MODE=api`, o logs con
      `MAIL_MODE=console`).
   3. `POST /api/v1/auth/verify-email` -> `200`.
   4. `POST /api/v1/auth/login` -> `202` y `challengeId` (sin token).
   5. Reciba el nuevo codigo.
   6. `POST /api/v1/auth/2fa/verify` -> `200` con `accessToken`.
3. **Sin verificar el correo** el login responde `403`.
4. **Codigo incorrecto** responde `400/401`; al agotar intentos, `429`.

### 7.4 Administrador bloqueado para crear pedidos

Implementacion:

- `ORDER_CREATE_ROLES = (CLIENTE,)` en `app/security/roles.py`.
- `require_roles` valida contra los roles que devuelve Usuarios.
- La tabla `orders` tiene `CHECK (customer_role = 'CLIENTE')` y el endpoint
  siempre persiste `customer_role = 'CLIENTE'`.
- Un INSERT directo con `customer_role = 'ADMIN'` falla en PostgreSQL.

Prueba:

1. Login como `jperez`.
2. `POST /api/v1/orders/` -> `403`.
3. `POST /api/v1/orders/{id}/approve` -> `403`.
4. En PostgreSQL:

```powershell
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "INSERT INTO orders (customer_id, customer_email, customer_role, status, total, currency)
   VALUES (gen_random_uuid(), 'admin@correo.com', 'ADMIN', 'PENDIENTE', 10, 'USD');"
# ERROR: new row violates check constraint "chk_orders_customer_role"
```

### 7.5 Separacion Operador / Cliente y acciones prohibidas

Implementacion:

- Todos los controladores de Usuarios, Roles, UserRoles y Auditoria usan
  `@Roles('ADMIN')`.
- Productos: escritura solo `OPERADOR` (`PRODUCT_WRITE_ROLES`).
- Ordenes: aprobacion/rechazo solo `OPERADOR`
  (`ORDER_DECISION_ROLES`).

Pruebas:

- Operador `GET /api/v1/users` -> `403`.
- Operador `GET /api/v1/audit` -> `403`.
- Cliente `POST /api/v1/products/` -> `403`.
- Cliente `POST /api/v1/orders/{id}/approve` -> `403`.
- Admin `POST /api/v1/products/` -> `403` (no altera precios).
- Operador `POST /api/v1/orders/` -> `403` (salvo que tambien tenga `CLIENTE`).

> Los unicos endpoints del servicio de Usuarios disponibles para cualquier
> usuario autenticado son `GET /api/v1/auth/me` y `POST /api/v1/auth/logout`
> (su propia sesion). Toda la gestion (`/users`, `/roles`, `/user-roles`,
> `/audit`) exige `ADMIN`, por lo que un `OPERADOR` recibe `403` en todos.

### 7.6 Escalada de privilegios

Implementacion en dos capas:

Capa backend (`src/user-roles/user-roles.service.ts`):

- Un ADMIN no puede modificar sus propios roles.
- Un ADMIN no puede adquirir `CLIENTE`/`OPERADOR` (evita autocomprarse).
- Un usuario con `CLIENTE`/`OPERADOR` no puede ser promovido a `ADMIN`.
- No se puede retirar `ADMIN` al ultimo administrador activo.
- Toda asignacion se ejecuta en transaccion con `app.actor_id`.

Capa PostgreSQL (`src/database/security-hardening.service.ts`):

- `trg_guard_user_roles` bloquea las mismas reglas aunque se intente por SQL.
- `trg_audit_user_roles` y `trg_audit_users` registran cambios.
- `audit_log` es append-only (`trg_audit_log_immutable`,
  `trg_audit_log_truncate`).

Pruebas:

1. Admin autoadjudicarse `CLIENTE` -> `403`.
2. Admin promover `mgomez` a `ADMIN` -> `403`.
3. Borrar `audit_log` por SQL -> error.
4. Modificar `user_roles` de `jperez` por SQL -> error.
5. Admin intentar crear/actualizar productos -> `403`.
6. Logout invalida tokens previos: `POST /api/v1/auth/logout` incrementa
   `token_version`; el token anterior deja de servir.

Ejemplo de prueba directa en la base de usuarios:

```powershell
docker compose exec -T users-db psql -U user_app -d user_db -c `
  "DELETE FROM audit_log;"
# ERROR: El registro de auditoria es append-only...

docker compose exec -T users-db psql -U user_app -d user_db -c `
  "UPDATE user_roles
      SET role_id = (SELECT id FROM roles WHERE rol = 'CLIENTE')
    WHERE user_id = (SELECT id FROM users WHERE username = 'jperez')
      AND role_id = (SELECT id FROM roles WHERE rol = 'ADMIN');"
# ERROR: Un ADMIN no puede adquirir roles de compra u operacion (autocompra)
```

---

## 8. Defensa en profundidad: base de datos

La revision puede empezar por aqui. Todas las restricciones son reales y se
instalan al arrancar (TypeORM `synchronize` + servicios de hardening).

### 8.1 Base de Usuarios (`user_db`)

Restricciones declarativas:

- `users.CHK_users_cedula`: cedula exactamente 10 digitos.
- `users.CHK_users_email`: formato de correo.
- `users.CHK_users_password_hash`: hash con longitud minima (nunca texto plano).
- `users.CHK_users_telefono`: telefono exactamente 10 digitos.
- Unicos: `UQ_users_cedula`, `UQ_users_username`, `UQ_users_email`,
  `UQ_users_telefono`.
- `auth_challenges.CHK_auth_challenges_purpose`: solo `EMAIL_VERIFICATION` o
  `LOGIN_2FA`.
- `auth_challenges.CHK_auth_challenges_attempts`: intentos dentro del maximo.

Triggers:

- `trg_guard_user_roles` (anti-escalada).
- `trg_audit_user_roles`, `trg_audit_users` (auditoria).
- `trg_audit_log_immutable`, `trg_audit_log_truncate` (append-only).

Verificacion:

```powershell
docker compose exec -T users-db psql -U user_app -d user_db -c `
  "SELECT conname, pg_get_constraintdef(oid)
     FROM pg_constraint
    WHERE conrelid = 'users'::regclass;"

docker compose exec -T users-db psql -U user_app -d user_db -c `
  "SELECT tgname FROM pg_trigger
    WHERE tgrelid IN ('users'::regclass, 'user_roles'::regclass, 'audit_log'::regclass)
      AND NOT tgisinternal;"
```

### 8.2 Base de Productos (`product_db`)

- `products.chk_product_precio_venta`: `precio_venta > 0`.
- `products.chk_product_stock`: `stock >= 0`.
- `products.chk_product_stock_minimo`: `stock_minimo >= 0`.
- SKU unico.
- Validacion equivalente en Pydantic (`gt=0`, `ge=0`).

```powershell
docker compose exec -T products-db psql -U product_user -d product_db -c `
  "UPDATE products SET precio_venta = 0 WHERE sku = 'PROD-001';"
# ERROR: new row violates check constraint "chk_product_precio_venta"
```

### 8.3 Base de Ordenes (`order_db`)

Restricciones declarativas:

| Objeto | Control |
| --- | --- |
| `orders.chk_orders_customer_role` | `customer_role = 'CLIENTE'` |
| `orders.chk_orders_status` | solo `PENDIENTE`, `APROBADA`, `RECHAZADA` |
| `orders.chk_orders_total_positive` | `total > 0` (no exoneraciones) |
| `orders.chk_orders_currency` | moneda ISO de 3 letras |
| `orders.chk_orders_no_self_approval` | `decided_by <> customer_id` |
| `orders.chk_orders_decision_consistency` | estado y campos de decision coherentes |
| `order_items.chk_order_items_unit_price` | `unit_price > 0` |
| `order_items.chk_order_items_quantity` | `1 <= quantity <= 1000` |
| `order_items.chk_order_items_subtotal` | `subtotal = ROUND(unit_price * quantity, 2)` |
| `order_items.chk_order_items_subtotal_positive` | `subtotal > 0` |
| `order_items.uq_order_items_order_product` | un producto por linea |
| `orders.idx_orders_customer`, `orders.idx_orders_status` | consultas acotadas |

Triggers:

| Trigger | Control |
| --- | --- |
| `trg_order_items_guard` | no modificar items de un pedido ya decidido |
| `trg_orders_guard_update` | cliente, email, rol y total inmutables; pedido decidido inmutable; sin autoaprobacion |
| `trg_orders_total_consistency` | al COMMIT, `total = suma(subtotales)` y al menos 1 item |
| `trg_order_items_total_consistency` | misma consistencia ante cambios de items |
| `trg_order_audit_immutable` / `trg_order_audit_truncate` | auditoria append-only |
| `trg_order_audit_orders` / `trg_order_audit_items` | auditoria de altas/cambios |

Verificacion:

```powershell
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "SELECT conname, pg_get_constraintdef(oid)
     FROM pg_constraint
    WHERE conrelid IN ('orders'::regclass, 'order_items'::regclass)
      AND contype IN ('c','u');"

docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "SELECT tgname FROM pg_trigger
    WHERE tgrelid IN ('orders'::regclass, 'order_items'::regclass, 'order_audit'::regclass)
      AND NOT tgisinternal;"
```

Pruebas negativas (deben fallar):

```powershell
# 1) Total inmutable
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "UPDATE orders SET total = 0.01 WHERE id = '<ORDER_ID>';"

# 2) Item de pedido aprobado inmutable
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "UPDATE order_items SET unit_price = 0.01 WHERE order_id = '<ORDER_ID>';"

# 3) Autoaprobacion directa
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "UPDATE orders
      SET status = 'APROBADA', decided_by = customer_id, decided_at = now()
    WHERE id = '<PENDING_ORDER_ID>';"

# 4) Auditoria append-only
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "DELETE FROM order_audit;"

# 5) Total negativo
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "INSERT INTO orders (customer_id, customer_email, customer_role, status, total, currency)
   VALUES (gen_random_uuid(), 'x@correo.com', 'CLIENTE', 'PENDIENTE', -5, 'USD');"
```

---

## 9. Trazabilidad STRIDE -> CWE -> codigo

> Resumen. La matriz completa (23 amenazas, 3 o mas por categoria, con activo,
> escenario e impacto, justificacion del CWE, evidencia y prueba) esta en
> [`docs/MATRIZ_STRIDE.md`](docs/MATRIZ_STRIDE.md).

| STRIDE | Amenaza | CWE | Control implementado | Codigo |
| --- | --- | --- | --- | --- |
| Spoofing | Robo/fuerza bruta de credenciales | CWE-307 | argon2id, rate limiting, bloqueo por intentos, 2FA obligatorio | `auth.service.ts`, `auth.controller.ts`, `app.module.ts` |
| Spoofing | Token JWT falsificado o de otro emisor | CWE-347 | Firma HS256, issuer/audience/alg, `tokenVersion`, roles releidos de BD | `jwt.strategy.ts`, `auth.module.ts` |
| Spoofing | Suplantacion via correo falso | CWE-345 | Blocklist de dominios, registros MX, codigo de verificacion al buzon | `email-domain.ts`, `auth.service.ts` |
| Tampering | Alterar precio/total desde el cliente | CWE-472 | DTO `extra=forbid`, precio copiado desde Productos, checks y triggers de consistencia | `schemas/order.py`, `endpoints/orders.py`, `models/order.py`, `hardening.py` |
| Tampering | Modificar pedidos ya decididos o la auditoria | CWE-284 | Triggers de inmutabilidad y auditoria append-only | `orders-service-fast-api/app/db/hardening.py`, `security-hardening.service.ts` |
| Tampering | Asignarse roles por mass assignment | CWE-915 | `RegisterDto` sin roles, `forbidNonWhitelisted`, registro fuerza `CLIENTE` | `register.dto.ts`, `users.service.ts`, `main.ts` |
| Repudiation | Negar haber creado/aprobado un pedido | CWE-778 | Auditoria con actor, trigger append-only, endpoints de auditoria | `hardening.py`, `internal.module.ts`, `endpoints/orders.py` |
| Information disclosure | Leer pedidos de otro cliente (IDOR) | CWE-639 | Validacion de dueno y alcance por rol en listar/consultar | `endpoints/orders.py` |
| Information disclosure | Exponer password/hashes o errores internos | CWE-209 | `select:false`, `@Exclude`, `ClassSerializerInterceptor`, filtro global de excepciones | `user.entity.ts`, `main.ts`, `all-exceptions.filter.ts` |
| Denial of service | Fuerza bruta o payloads enormes | CWE-770 | Throttler global, limites de pagina/items/cantidad, timeouts HTTP | `app.module.ts`, `schemas/order.py`, `endpoints/orders.py` |
| Elevation of privilege | Admin se asigna roles para autocomprarse | CWE-269 | Regla backend + trigger `trg_guard_user_roles` | `user-roles.service.ts`, `security-hardening.service.ts` |
| Elevation of privilege | Admin crea pedidos o aprueba | CWE-285 | `ORDER_CREATE_ROLES`/`ORDER_DECISION_ROLES` + `CHECK customer_role` | `orders-service-fast-api/app/security/roles.py`, `endpoints/orders.py`, `models/order.py` |
| Elevation of privilege | Operador usa el servicio de Usuarios | CWE-863 | Todos los endpoints de Usuarios/Roles/Auditoria son `@Roles('ADMIN')` | `users.controller.ts`, `roles.controller.ts`, `user-roles.controller.ts`, `internal.module.ts` |
| Elevation of privilege | Cliente altera catalogo o aprueba | CWE-863 | Escritura de productos solo `OPERADOR`; aprobacion solo `OPERADOR` | `product-service-fast-api/app/security/roles.py`, `endpoints/products.py` |
| Elevation of privilege | Llamadas internas no autorizadas | CWE-522 | `X-Internal-Api-Key` con comparacion en tiempo constante | `internal.module.ts`, `clients/user_service.py` |

---

## 10. Prueba automatizada

Con el stack levantado:

```powershell
./scripts/smoke-test.ps1
```

El script comprueba:

- salud de los 3 servicios;
- login 2FA de cliente, admin y operador;
- creacion de pedido por cliente y aprobacion por operador;
- admin y operador bloqueados para crear pedidos;
- cliente bloqueado para aprobar;
- operador/cliente bloqueados en Usuarios;
- cliente y admin bloqueados para escribir productos;
- admin bloqueado para autoasignarse roles y para promover clientes a admin;
- correo `example.com` rechazado;
- defensa en PostgreSQL: total inmutable, items inmutables, autoaprobacion,
  auditoria append-only, `customer_role` ADMIN, total negativo, correo invalido
  y escalada de roles.

Opciones:

```powershell
./scripts/smoke-test.ps1 -SkipDb        # solo pruebas HTTP
./scripts/smoke-test.ps1 -HealthTimeoutSeconds 180
./scripts/smoke-test.ps1 -BaseUrlOrders http://localhost:8101
```

Si se ejecuta dos veces seguidas en menos de un minuto, el rate limit de login
(5 por minuto por IP) puede devolver `429`. Espere un minuto o reinicie el
servicio.

Para las reglas de negocio complementarias (tampering de precios, multirol,
CRUD del operador, aislamiento de lectura y pruebas extra de PostgreSQL):

```powershell
./scripts/business-rules-test.ps1
```

El script asume los nombres de base/usuarios por defecto del compose. Si cambio
`USERS_DB_USER`, `ORDERS_DB_USER`, etc., ajuste los parametros internos o las
variables de `.env`.

---

### 10.1 Principios de seguridad (Zero Trust, mínimo privilegio, defensa en profundidad, Shift Left)

| Principio | Cómo se aplica | Dónde | Prueba |
| --- | --- | --- | --- |
| **Zero Trust** | Cada solicitud protegida valida el JWT contra Usuarios (`/auth/me`), revalida al cliente por la API interna y comprueba el acceso a la orden concreta (dueño o rol). Las respuestas de Usuarios y Productos se validan antes de usarse | `app/security/dependencies.py`, `app/clients/*.py`, `endpoints/orders.py` | `smoke-test.ps1`, `business-rules-test.ps1` |
| **Mínimo privilegio (roles)** | ADMIN solo gestiona usuarios; OPERADOR catálogo y aprobación; CLIENTE crea y ve sus pedidos | `app/security/roles.py` | `smoke-test.ps1` (403 por rol) |
| **Mínimo privilegio (BD)** | Órdenes atiende con `orders_app`: `SELECT/INSERT/UPDATE` en `orders`, `SELECT/INSERT` en `order_items` y `order_audit`. Sin `DELETE`, `TRUNCATE`, DDL ni roles administrativos. La cuenta dueña `order_user` solo prepara el esquema al arrancar | `app/db/least_privilege.py`, `app/db/session.py`, `compose.yaml` (`DB_APP_USER`) | `security-principles-test.ps1` |
| **Defensa en profundidad** | Reglas en el backend **y** en PostgreSQL (CHECK, triggers, auditoría append-only). Cada solicitud tiene un `X-Request-Id` que se devuelve, se registra en un log JSON y se propaga a Usuarios y Productos. Los logs no guardan cabeceras, tokens ni cuerpos | `app/core/request_context.py`, `app/db/hardening.py` | `security-principles-test.ps1` |
| **Shift Left** | En cada `push` y `pull request` GitHub Actions levanta todo y ejecuta las tres suites de pruebas; si una falla, el cambio queda en rojo antes de integrarse. La salida queda como artefacto `evidencias-pruebas` | `.github/workflows/pruebas-seguridad.yml` | Pestaña **Actions** del repositorio |

### 10.2 Pruebas de integridad (seccion 3 del enunciado)

```powershell
./scripts/integrity-test.ps1
```

| Caso | Resultado esperado | Estado final verificado |
| --- | --- | --- |
| Creacion valida (CLIENTE) | **201**, pedido `PENDIENTE` | +1 pedido y +1 item en `order_db` |
| Sin token / ADMIN / OPERADOR crean pedido | **401 / 403 / 403** | Pedidos, items y auditoria sin cambios |
| CLIENTE aprueba; multirrol aprueba su propio pedido | **403** | Sin cambios y el pedido sigue `PENDIENTE` |
| `unit_price` en el cuerpo, cantidad 0, sin items, `product_id` invalido | **422** | Sin cambios |
| Un producto valido + uno inexistente | **404** | Sin cambios (sin registros parciales) |
| INSERT directo: cantidad 0, FK inexistente, rol ADMIN (`orders_app`) | Error de PostgreSQL (CHECK / FK) | Sin cambios |
| Transaccion con pedido + item invalido | Error y **ROLLBACK** | 0 pedidos, 0 items y 0 eventos de auditoria persistidos |
| Transaccion con total distinto a la suma de items | Falla al hacer **COMMIT** (trigger diferido) | 0 registros persistidos |
| Transaccion con pedido sin items | Falla al hacer **COMMIT** | 0 registros persistidos |

Prueba de los principios (con el stack levantado):

```powershell
./scripts/security-principles-test.ps1
```

Comprueba que `orders_app` **no** puede `DELETE`, `TRUNCATE`, `DROP`, `CREATE`,
desactivar triggers ni modificar ítems; que el servicio está conectado con
`orders_app`; que el `X-Request-Id` vuelve en la respuesta y queda en el log; y que
el token enviado **no** aparece en los logs.

---

## 11. Coleccion Postman

Archivos:

- `postman/SecureShop.postman_collection.json`
- `postman/SecureShop.postman_environment.json`

Pasos:

1. Importe ambos archivos en Postman y seleccione el environment
   **SecureShop Local**.
2. Ejecute la carpeta **00 Health**.
3. Ejecute los login de la carpeta **01 Auth y 2FA**. Cada uno devuelve
   `challengeId` y lo guarda en una variable.
4. Lea los codigos de los logs:

   ```powershell
   docker compose logs users-service | Select-String "codigo=" | Select-Object -Last 5
   ```

5. Copie cada codigo en las variables `clientTwoFactorCode`,
   `adminTwoFactorCode`, `operatorTwoFactorCode` y `multiTwoFactorCode`.
6. Ejecute los requests **Verificar 2FA** correspondientes. El token se guarda
   en `clientToken`, `adminToken`, `operatorToken` o `multiToken`.
7. Ejecute las carpetas **02 Usuarios y roles**, **03 Productos** y
   **04 Ordenes** en orden.

La coleccion incluye casos positivos y negativos (403/422/400) para demostrar
los controles.

---

## 12. Pruebas manuales minimas para la defensa

### A. Validacion en base de datos (primera capa)

```powershell
# Ver restricciones y triggers reales
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "SELECT conname, pg_get_constraintdef(oid) FROM pg_constraint
    WHERE conrelid = 'orders'::regclass;"
docker compose exec -T orders-db psql -U order_user -d order_db -c `
  "SELECT tgname FROM pg_trigger WHERE tgrelid = 'orders'::regclass AND NOT tgisinternal;"
```

Ejecute una de las pruebas negativas de la seccion 8.3 y muestre el error de
PostgreSQL. Con eso se demuestra que la regla no vive solo en el backend.

### B. Registro con correo real + 2FA

1. `POST /api/v1/auth/register` con un correo real (no `example.com`).
2. Verifique el codigo recibido en el buzon (o en logs si usa `console`).
3. `POST /api/v1/auth/verify-email`.
4. `POST /api/v1/auth/login` -> `202` sin token.
5. Reciba el codigo 2FA.
6. `POST /api/v1/auth/2fa/verify` -> `200` con token.
7. Muestre que con `atacante@example.com` el registro responde `400`.

### C. Cliente crea pedido

```powershell
$clientToken = ./scripts/login.ps1 -Identifier mgomez -Password 'ClaveSegura2026!'
$products = Invoke-RestMethod -Uri 'http://localhost:8000/api/v1/products/?page=1&limit=20' `
  -Headers @{ Authorization = "Bearer $clientToken" }
$product = $products | Where-Object { $_.estado -eq $true -and $_.stock -gt 0 } | Select-Object -First 1

$order = Invoke-RestMethod -Method Post -Uri 'http://localhost:8001/api/v1/orders/' `
  -ContentType 'application/json' `
  -Headers @{ Authorization = "Bearer $clientToken" } `
  -Body (@{ items = @(@{ product_id = $product.id; quantity = 1 }) } | ConvertTo-Json -Depth 5)

$order | ConvertTo-Json -Depth 5
```

Se espera `201`, estado `PENDIENTE`, `total > 0` y `unit_price` igual al precio
del catalogo. Un intento de enviar `unit_price` en el body devuelve `422`.

### D. Admin bloqueado para pedidos

```powershell
$adminToken = ./scripts/login.ps1 -Identifier jperez -Password 'ClaveSegura2026!'

Invoke-RestMethod -Method Post -Uri 'http://localhost:8001/api/v1/orders/' `
  -ContentType 'application/json' `
  -Headers @{ Authorization = "Bearer $adminToken" } `
  -Body (@{ items = @(@{ product_id = $product.id; quantity = 1 }) } | ConvertTo-Json -Depth 5)
# 403 Forbidden
```

Muestre tambien el INSERT directo con `customer_role = 'ADMIN'` de la seccion
7.4.

### E. Controles contra escalada

1. Admin intenta `POST /api/v1/user-roles` con su propio `userId` y el rol
   `CLIENTE` -> `403`.
2. Admin intenta promover a `mgomez` a `ADMIN` -> `403`.
3. Operador intenta `GET /api/v1/users` -> `403`.
4. Admin intenta `POST /api/v1/products/` -> `403`.
5. Borrar `audit_log` por SQL -> error.
6. `cvega` (multirrol) crea un pedido y intenta aprobarlo -> `403`; aprueba el
   pedido de otro cliente -> `200`.
7. Logout: guarde un token, ejecute `POST /api/v1/auth/logout` y reutilice el
   token -> `401`.

---

## 13. Estructura del repositorio

```text
.
├── compose.yaml          # Unico compose: 3 servicios + 3 BD + seeds (usuarios, productos, ordenes)
├── docs/MATRIZ_STRIDE.md   # Analisis y matriz STRIDE -> CWE -> control -> evidencia -> prueba
├── evidencias/             # Salida de las pruebas, seed de ordenes y ejemplos de respuestas
├── .env.example                # Opcional; el compose funciona sin el
├── ms-users-nestjs/            # Microservicio de Usuarios
├── product-service-fast-api/   # Microservicio de Productos
├── orders-service-fast-api/    # Microservicio de Ordenes (nuevo)
├── postman/                    # Coleccion + environment
└── scripts/
    ├── login.ps1               # Login de dos pasos; lee el codigo de logs
    ├── smoke-test.ps1          # Pruebas E2E + pruebas negativas de BD
    ├── business-rules-test.ps1 # Tampering, multirol, CRUD y BD extra
    ├── security-principles-test.ps1 # Mínimo privilegio en BD + correlación
    └── integrity-test.ps1       # Creacion, rechazos con estado de BD, restricciones y rollback
.github/workflows/pruebas-seguridad.yml  # Shift Left: pruebas en cada push/PR
```

---

## 14. Solucion de problemas

| Sintoma | Causa / solucion |
| --- | --- |
| `failed to connect to the docker API` | Docker Desktop no esta iniciado. Abralo y espere a que el engine este listo. |
| `users-service` queda unhealthy | Revise `docker compose logs users-service`. Puede ser que el seed aun no termine; el servicio espera `service_completed_successfully`. |
| Login responde `403` "correo aun no verificado" | El usuario se registro pero no ejecuto `/auth/verify-email`, o el seed no se ejecuto. |
| No aparece `codigo=` en logs | `MAIL_MODE` no es `console`, o el login no llego al paso 1. Revise `MAIL_MODE` y los logs. |
| Registro responde `400` "sin registros MX" | El dominio no tiene MX o no hay DNS. Use un correo real o, solo para demo offline, `EMAIL_REQUIRE_MX=false`. |
| Registro responde `409` | Cedula, email o telefono ya registrados. Cambie los valores de prueba. |
| Login `429` | Rate limit (5 por minuto por IP). Espere y reintente. |
| Pedido `409` stock insuficiente | El producto no tiene stock suficiente. Elija otro o ajuste stock con el operador. |
| Puerto ocupado | Detenga el proceso que usa `3001`, `8000` u `8001`, o cambie el puerto publicado (`USERS_HOST_PORT`, `PRODUCTS_HOST_PORT`, `ORDERS_HOST_PORT`). |
| Quiere empezar de cero | `docker compose down -v` y `docker compose up --build -d`. |

---

## 15. Validacion realizada

Validacion estatica:

- `ms-users-nestjs`: `npm run build` exitoso.
- `product-service-fast-api`: `python -m compileall app` exitoso.
- `orders-service-fast-api`: `python -m compileall app` exitoso.
- `docker compose config` valido.
- `scripts/login.ps1`, `scripts/smoke-test.ps1` y
  `scripts/business-rules-test.ps1` validados sintacticamente.
- Coleccion y environment de Postman validados como JSON.

Validacion end-to-end ejecutada con los 3 servicios y las 3 bases en contenedores:

- `scripts/smoke-test.ps1` ejecutado completo: **todas las pruebas pasaron**
  (salud, login 2FA de cliente/admin/operador, catalogo, pedido creado por
  cliente y aprobado por operador, bloqueos de rol, autoescalada, correo falso
  y 9 pruebas negativas directas en PostgreSQL).
- Registro con correo real (dominio con MX) verificado de punta a punta:
  registro -> codigo de verificacion -> `verify-email` -> login con password ->
  codigo 2FA -> JWT -> `/auth/me` con rol `CLIENTE`.
- Pruebas complementarias (`scripts/business-rules-test.ps1`): `unit_price`/`total`
  inyectados en el DTO rechazados con `422`; precio y total copiados desde
  Productos; usuario multirol `CLIENTE+OPERADOR` no puede aprobar su propio
  pedido; cliente no lee pedidos ajenos; operador con CRUD completo de productos
  y bloqueado en Usuarios; inmutabilidad de item/cliente, `TRUNCATE` de
  auditorias y precio de item rechazados por PostgreSQL.

Nota de ejecucion: el host donde se valido tenia el puerto `8001` ocupado por
otro proyecto, por lo que se publico Ordenes en `8101` mediante
`ORDERS_HOST_PORT` sin modificar el compose. Con los puertos libres, los valores
por defecto (`3001`, `8000`, `8001`) funcionan tal cual.
