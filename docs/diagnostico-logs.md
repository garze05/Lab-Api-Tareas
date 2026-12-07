# Laboratorio de prácticas operativas DevOps

## Enlaces

- Repositorio en el tag `lab-ops`: https://github.com/garze05/Lab-Api-Tareas/releases/tag/lab-ops
- Ejecución completa en verde, con el resumen y el artefacto de logs: https://github.com/garze05/Lab-Api-Tareas/actions/runs/47742684728
- Ejecución detenida por un quality gate: https://github.com/garze05/Lab-Api-Tareas/actions/runs/47743988134/job/146381469274?pr=24

## 2. Diagnóstico con logs (casos 1 a 3)

### Caso 1

**Evidencia:**

En `salida_smoke.txt`:

```text
curl: (7) Failed to connect to localhost port 8080 after 0 ms: Couldn't connect to server
SMOKE FALLO: /health no responde
```

En `logs_contenedor.txt`:

```text
[2026-11-01 20:02:54 +0000] [1] [INFO] Listening at: http://0.0.0.0:8000 (1)
ModuleNotFoundError: No module named 'app'
[2026-11-01 20:02:55 +0000] [1] [ERROR] Reason: Worker failed to boot.
```

**Causa probable:** el smoke test no logra conectarse porque la aplicación no termina de arrancar. Gunicorn comienza a escuchar en el puerto 8000, pero falla al importar `app` y el proceso se cierra. Por eso, aumentar los reintentos de conexión no resolvería el problema.

El error apunta al contenido o a la ubicación del código dentro de la imagen. Al revisar después el Dockerfile del caso, se confirma que tiene `WORKDIR /app` y `COPY app/ .`. Esa copia deja el contenido del paquete directamente en `/app`, cuando el comando `app:create_app()` necesita poder importar el paquete `app` desde ese directorio.

**Corrección:** cambiar la instrucción a `COPY app/ app/`, para conservar el paquete en `/app/app`. Después se debe construir una imagen nueva y comprobar su arranque antes de promoverla.

**Control:** esperar a que el contenedor esté `healthy` antes del smoke test permitiría detener el despliegue al detectar que la API no arranca. Para encontrarlo todavía antes, se puede comprobar la importación y creación de la aplicación dentro de la imagen recién construida, antes de publicarla. La validación del código en el runner no basta si el problema aparece al copiarlo a la imagen. Guardar los logs aunque falle el job permite distinguir este error de un problema de red.

### Caso 2

**Evidencia:**

En `salida_smoke.txt`:

```text
OK /health
OK /version -> {"ambiente":"staging","version":"dev"}
SMOKE FALLO: se esperaba la version 3f9c2e1a7b4d5c6e8f9a0b1c2d3e4f5a6b7c8d9e
```

En `logs_contenedor.txt`:

```text
2026-11-01 20:04:27,646 INFO api_tareas Iniciando API de tareas version=dev ambiente=staging token_configurado=si
2026-11-01 20:04:32,993 INFO api_tareas GET /version -> 200
```

**Causa probable:** la API está disponible, pero no informa la versión esperada. El ambiente es `staging` y el token está configurado; el fallo está en la identificación de la versión. El valor `dev` coincide con el valor por defecto de `APP_VERSION`, por lo que lo más probable es que, al simplificar la construcción, se haya omitido el argumento que pasa el SHA a la imagen.

Los logs permiten comprobar la diferencia de versiones, pero no muestran el comando de construcción. Habría que revisar ese paso para confirmar la omisión y descartar que se haya desplegado otra imagen o sobrescrito `APP_VERSION` al arrancar.

**Corrección:** restaurar `--build-arg APP_VERSION="$GITHUB_SHA"` en la construcción y conservar `ARG APP_VERSION` y `ENV APP_VERSION=${APP_VERSION}` en el Dockerfile. También se debe comprobar que el despliegue use la imagen etiquetada con ese mismo SHA y no cambie su versión mediante una variable de ejecución.

**Control:** pasar `VERSION_ESPERADA` al smoke test y exigir que coincida con `/version`. Este control ya detecta el problema en la salida del caso e impide desplegar a producción una versión que no se puede relacionar con el commit esperado. El health check por sí solo no lo detectaría, la API puede estar sana y aun así informar otra versión.

### Caso 3

**Evidencia:**

En `salida_smoke.txt`:

```text
OK /version -> {"ambiente":"produccion","version":"3f9c2e1a7b4d5c6e8f9a0b1c2d3e4f5a6b7c8d9e"}
OK la version desplegada es 3f9c2e1a7b4d5c6e8f9a0b1c2d3e4f5a6b7c8d9e
Smoke test superado
```

En `logs_contenedor.txt`:

```text
2026-11-01 20:04:35,502 INFO api_tareas Iniciando API de tareas version=3f9c2e1a7b4d5c6e8f9a0b1c2d3e4f5a6b7c8d9e ambiente=produccion token_configurado=no
2026-11-01 20:04:41,010 INFO api_tareas POST /tareas -> 201
```

**Causa probable:** producción arrancó sin un `API_TOKEN` efectivo. En esta aplicación, cuando el token está vacío o no existe, las escrituras no exigen autenticación. Eso explica que puedan aparecer tareas creadas fuera del equipo aunque el despliegue haya quedado en verde.

El problema corresponde a la configuración del ambiente o a cómo se pasa al contenedor. Se debe revisar si el secreto existe en `produccion`, si el job usa ese environment y si el paso de despliegue lo recibe y lo pasa a Docker. Los logs no permiten distinguir cuál de esas configuraciones falta. Se confirma que el servicio arrancó sin token y aceptó una creación.

**Corrección:** configurar el secreto `API_TOKEN` de producción y pasarlo mediante `env:` y `docker run -e API_TOKEN`. Su valor debe ser distinto del de staging. Después se debe volver a desplegar y comprobar que el arranque indique `token_configurado=si`, sin imprimir el secreto.

**Control:** hacer fallar el paso de despliegue si `API_TOKEN` está vacío, mostrando solo que falta configuración. Como comprobación adicional, un POST sin token en producción debería responder 401. El smoke test del caso comprueba disponibilidad y versión, pero no autenticación, por eso termina bien aunque la configuración sea insegura.

## 3. Uso de IA

Se utilizó OpenAI Codex para verificar el análisis de los logs, y ayuda con la redaccion.
