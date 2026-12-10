## 1. Arquitectura de Microservicios y Roles

El proyecto parte de los microservicios previos (*Usuarios* y *Productos*) y exige la integración de un nuevo **Microservicio de Órdenes*, respetando la separación estricta de responsabilidades y bases de datos:

* *Microservicio de Usuarios:* Se encarga únicamente de registrar usuarios, gestionar roles y asignar roles.
* *Microservicio de Productos:* Gestiona el catálogo de productos en su propia base de datos.
* *Microservicio de Órdenes (Nuevo):* Permite la creación y gestión de pedidos. Debe consumir los microservicios de Usuarios y Productos vía *APIs* y *validar previamente la existencia* tanto del cliente como del producto en sus respectivas bases de datos antes de procesar cualquier orden.



| Rol | Permisos Permitidos | Restricciones Estrictas |
| --- | --- | --- |
| *Administrador* | Gestión de usuarios y asignación de roles. | *No puede crear pedidos* (si el sistema lo permite, reprueba la validación). |
| *Operador* (nuevo) | CRUD completo de productos; aprobar o rechazar órdenes. | *Prohibido* realizar cualquier acción en el microservicio de usuarios. |
| *Cliente* | Consultar/seleccionar productos y crear órdenes. | Enjaulado a funciones de cliente; sin acceso a gestión ni aprobación. |

---

## 2. Seguridad, Amenazas y Controles Obligatorios

* *Trazabilidad STRIDE → CWE → Código:* Toda amenaza identificada con *STRIDE* debe estar asociada a un estándar *CWE válido, contar con controles planificados y tener esos controles **implementados y funcionales* en la aplicación.

* *Autenticación y Suplantación de Identidad:* Implementar *doble autenticación (2FA)* mediante código de verificación enviado al correo electrónico. Exigir el registro e inicio de sesión exclusivamente con *correos reales y verificables* (por ejemplo, inicio de sesión con Google + verificación por código), bloqueando correos falsos.


* *Control de Múltiples Roles y Escalada de Privilegios:* El sistema *debe permitir que un usuario tenga múltiples roles* (limitar a un solo rol por usuario no es aceptado como control válido). Implementar reglas de negocio propias para evitar escalada de privilegios (como un administrador asignándose roles para autocomprarse, alterar precios, exonerarse pagos o borrar logs).


* *Defensa en Profundidad (Enfoque en Base de Datos):* Las validaciones deben existir en todas las capas (backend y *base de datos*). La revisión iniciará validando las restricciones a nivel de base de datos; si falla esa capa, la evaluación se detiene ahí.

---

## 3. Despliegue y Criterios de Entrega

* *Un único docker-compose:* Todo el ecosistema (los tres microservicios y sus respectivas bases de datos) debe levantarse mediante **un solo archivo docker-compose** alojado en el repositorio.
* *Portabilidad total:* El docente clonará el repositorio y ejecutará el docker-compose directamente en su equipo, por lo que el proyecto debe ser 100 % replicable sin depender de configuraciones locales.
* *Flujo de prueba en la defensa:* Se verificará la validación (Validación por capas en SECURESHOP) en base de datos, el registro con correo real y 2FA, la creación de pedidos con un usuario cliente, el bloqueo de pedidos para el rol administrador y la efectividad de los controles contra escalada de privilegios.