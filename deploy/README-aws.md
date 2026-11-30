# Despliegue de M4 en AWS

Al recibir un push en `main`, el workflow ejecuta las pruebas y publica la imagen. Si todo pasa, despliega en la instancia el commit correspondiente y verifica `/health/ready`. Los pull requests y los tags no despliegan.

## Configuracion en GitHub

Configurar los secretos `AWS_SSH_PRIVATE_KEY` y `AWS_SSH_KNOWN_HOSTS`, y las variables `AWS_DEPLOY_HOST` y `AWS_DEPLOY_USER`. La clave SSH debe estar autorizada en la instancia; `known_hosts` debe contener la clave del servidor verificada por un canal confiable. No incluir secretos en el repositorio.

## Configuracion en EC2

El repositorio debe existir en `/home/ubuntu/2026-03-TPI`, con Docker Compose y permisos para usar Docker. Completar `deploy/.env` y crear `deploy/compose.local.yml` segun la configuracion del ambiente. El archivo local conserva el mapeo del puerto publico y los ajustes particulares de la instancia. No se elimina ni modifica por el despliegue.

El frontend publica el puerto 3002 por defecto. Grafana usa el 3000. Si el frontend debe usar otro puerto, configurar `FRONTEND_PORT` en `deploy/.env` con un puerto libre. Si la instancia publica el frontend solo en loopback, acceder mediante un tunel SSH (`ssh -N -L 3002:127.0.0.1:3002 ubuntu@<host>`) y abrir `http://localhost:3002`.

El job descarga la version de `main`, verifica que corresponda al commit de la ejecucion, actualiza el checkout sin modificar archivos versionados locales y ejecuta `deploy/desplegar-aws.sh`. Se utiliza la etiqueta `sha-` con los primeros siete caracteres del commit; al finalizar se guarda en `deploy/.deployed-image`. Los volumenes no se eliminan. La verificacion comprueba la salud de la API y consulta `/health/ready` a traves del proxy del frontend. Una falla posterior al inicio de la actualizacion requiere intervenir: no hay rollback automatico de imagen ni de base de datos.

La instancia necesita acceso saliente al repositorio y a GHCR, y aceptar SSH desde el runner. Coordinar el acceso de red con el administrador. Keycloak de prueba no debe exponerse publicamente; HTTP en puerto 80 es solo para pruebas.
