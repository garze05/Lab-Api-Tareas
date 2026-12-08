# API de tareas

Aplicación de laboratorio del curso SOFT-756 (Implementación de CI/CD y Prácticas DevOps). Es una
API pequeña en Python (Flask) que guarda tareas en memoria. El código de la aplicación casi no
cambia durante el curso: lo que crece es el **pipeline** que la construye, la prueba, la empaqueta
y la despliega.

## Endpoints

| Método | Ruta | Respuesta |
|---|---|---|
| GET | `/health` | `{"estado": "ok"}` si la API está viva |
| GET | `/version` | Versión desplegada y ambiente (`APP_VERSION`, `APP_ENV`) |
| GET | `/tareas` | Lista de tareas |
| GET | `/tareas/<id>` | Una tarea, o 404 |
| POST | `/tareas` | Crea una tarea con `{"titulo": "..."}`; 201, o 400 si el título no es válido |
| PATCH | `/tareas/<id>/hecha` | Marca la tarea como hecha y la devuelve con HTTP 200; 404 si no existe. No requiere cuerpo. |

Si la variable `API_TOKEN` tiene valor, `POST /tareas` y `PATCH /tareas/<id>/hecha` exigen el encabezado
`Authorization: Bearer <token>`. Las lecturas no lo exigen.

Repetir `PATCH /tareas/<id>/hecha` mantiene la tarea hecha y devuelve HTTP 200.

## Configuración

| Variable | Para qué sirve | Valor por defecto |
|---|---|---|
| `APP_ENV` | Nombre del ambiente (desarrollo, staging, produccion) | `desarrollo` |
| `APP_VERSION` | Versión que reporta `/version` | `dev` |
| `API_TOKEN` | Token que protege `POST /tareas` | sin valor (no se exige) |

## Correr en local

Requisitos: Python 3.10 o posterior, Git y una terminal Bash (en Windows, **Git Bash**).

```bash
python -m venv .venv
source .venv/bin/activate          # en Windows (Git Bash): source .venv/Scripts/activate
python -m pip install -r requirements-dev.txt
bash scripts/pruebas.sh            # corre las pruebas
python -m flask --app app run --port 8000
```

Con la API en marcha, en otra terminal:

```bash
bash scripts/smoke.sh http://localhost:8000
```

Resultado esperado:

```text
Smoke test contra http://localhost:8000
OK /health
OK /version -> {"ambiente":"desarrollo","version":"dev"}
OK /tareas
Smoke test superado
```

## Estructura

```text
app/            código de la API (config.py lee las variables de entorno)
tests/          pruebas con pytest
scripts/        pruebas.sh y smoke.sh: los mismos comandos en local y en el pipeline
docs/           documentación del flujo de entrega
requirements.txt       dependencias de la aplicación, con versión fija
requirements-dev.txt   dependencias para desarrollar y probar
```
## Despliegue y rollback

### Justificación del .dockerignore

El archivo `.dockerignore` excluye archivos innecesarios del contexto de construcción de Docker.

| Línea | Justificación |
|---|---|
| `.git` | Excluye el historial y los metadatos de Git; la versión se identifica mediante el SHA de la imagen. |
| `.github` | Excluye los workflows de GitHub Actions, que no se necesitan para ejecutar la API. |
| `.venv` | Excluye el entorno virtual local; las dependencias se instalan dentro de la imagen. |
| `venv` | Excluye entornos virtuales creados con este nombre alternativo. |
| `**/__pycache__` | Excluye los directorios de caché de Python en cualquier nivel. |
| `**/*.pyc` | Excluye archivos compilados de Python generados localmente. |
| `.pytest_cache` | Excluye la caché de pytest, utilizada solamente durante las pruebas. |
| `.ruff_cache` | Excluye la caché del analizador Ruff. |
| `.coverage` | Excluye los datos de cobertura de pruebas. |
| `htmlcov` | Excluye los reportes HTML de cobertura. |
| `reportes` | Excluye los reportes JUnit generados por las pruebas. |
| `tests` | Excluye las pruebas. El pipe CI las ejecuta antes del empaquetado. |
| `docs` | Excluye la documentación, innecesaria para ejecutar la API. |
| `.env` | Evita enviar configuración local y posibles secretos al contexto de construcción. |

### Comparación de tamaños

Se comparan las imágenes de la aplicación construidas con ambas bases, utilizando la columna **DISK USAGE** de `docker image ls` en los logs del job de empaquetado.

| Imagen base | DISK USAGE |
|---|---|
| `python:3.12` | 1.61 GB |
| `python:3.12-slim` | 188 MB |

Se elige `python:3.12-slim` porque incluye una base más reducida y permite ejecutar Flask y Gunicorn con las dependencias de esta aplicación. Esto evita incorporar herramientas del sistema que la API no necesita.

### Identificación del commit

El pipeline publica la imagen con este formato:

```text
ghcr.io/garze05/lab-api-tareas:<SHA-completo-del-commit>
```

El tag identifica el commit utilizado para construirla. El pipeline también guarda ese SHA en la etiqueta `org.opencontainers.image.revision` y en `APP_VERSION`, que la API devuelve mediante `GET /version`.

Por tanto, se puede relacionar una versión desplegada con su código consultando el tag de la imagen, sus metadatos o la respuesta de `/version`.

### Cuándo y cómo ejecutar rollback

El rollback permite volver a ejecutar una imagen previamente validada cuando una versión nueva falla después del empaquetado o del despliegue. La imagen anterior debe existir en GHCR.

Para ejecutarlo se siguen los siguientes pasos:

1. Identificar el SHA completo, de 40 caracteres, del último commit cuya imagen funcionaba correctamente.
2. Entrar en GitHub → Actions → Rollback → Run workflow.
3. Seleccionar la rama que contiene el workflow actualizado.
4. Introducir el SHA anterior en el campo `sha` y ejecutar.
5. Comprobar que el job y el smoke test terminan en verde. Revisar que `/version`, mostrado en el log, corresponde al SHA seleccionado.

El workflow descarga la imagen de GHCR y la ejecuta con la configuración del environment `staging`. Después valida `/health`, `/version` y `/tareas` mediante el smoke test.
