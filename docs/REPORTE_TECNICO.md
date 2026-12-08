# Reporte técnico - Pipeline CI/CD de la API de tareas

> Autor: Gabriel Rodríguez Ovares · Curso: SOFT-756
> Repositorio: [garze05/Lab-Api-Tareas](https://github.com/garze05/Lab-Api-Tareas)
> Tag de entrega: `proyecto-final`

## 1. Resumen

La API de tareas usa la libreria Flask de Python, y guarda sus datos en memoria. El pipeline de GitHub Actions valida
cambios por pull request antes de integrarlos a `main`.
Después del merge, construye una imagen Docker identificada por el SHA del commit y la publica
en GHCR. Despliega esa misma imagen en staging y, tras aprobación humana, en producción.
Cada despliegue comprueba salud y versión, conserva logs y genera un resumen de ejecución.

El proyecto integra los laboratorios de CI, CD y prácticas operativas. El cambio que se aplicó a la API fue integrar un nuvo endpoint `PATCH /tareas/<id>/hecha`, que marca una tarea como hecha, conserva la autenticación de las escrituras y devuelve 404 si la tarea no existe. Sus pruebas verifican el resultado, la repetición de la operación y el rechazo de solicitudes sin un token válido cuando se exige autenticación.
El [PR #26](https://github.com/garze05/Lab-Api-Tareas/pull/26) llevó este cambio hasta producción.

## 2. Flujo del pipeline

```mermaid
flowchart TD
    A["Cambio y pruebas locales en una rama"] --> B["Pull request hacia main"]
    B --> C["Job ci: dependencias, lint, build y pruebas"]
    C --> D{"¿CI aprobado?"}
    D -- No --> E["Corregir en la rama; merge bloqueado"]
    E --> A
    D -- Sí --> F["Merge a main"]
    F --> G["Job ci: revalidar el commit integrado"]
    G -- Fallo --> X["Detener el flujo"]
    G -- Éxito --> H["Job empaquetar: construir y publicar imagen por SHA"]
    H --> I["Job staging: descargar imagen y ejecutar contenedor"]
    I --> J{"¿Health check y smoke test OK?"}
    J -- No --> X
    J -- Sí --> K{"Aprobación del environment produccion"}
    K -- Rechazada --> X
    K -- Aprobada --> L["Job produccion: desplegar la misma imagen"]
    L --> M{"¿Health check y smoke test OK?"}
    M -- No --> N["Despliegue fallido: revisar logs y decidir recuperación"]
    M -- Sí --> O["Producción validada; logs y resumen disponibles"]
    R["workflow_dispatch de Rollback con SHA anterior"] --> S["Job rollback: desplegar imagen existente en staging"]
    S --> T["Smoke test contra el SHA solicitado; conservar logs"]
```

El [workflow principal](../.github/workflows/ci-cd.yml) se activa por `pull_request` hacia
`main`, `push` a `main` y ejecución manual (`workflow_dispatch`). En un PR solo se ejecuta CI:
la condición de `empaquetar` excluye ese evento y los jobs dependientes se omiten.
En un push a `main`, o en una ejecución manual, se habilita el flujo completo si CI pasa.
La ejecución manual usa el commit de la rama seleccionada y respeta las restricciones de los
environments.

Las dependencias son `empaquetar a ci`, `staging a empaquetar` y
`produccion a empaquetar + staging`. La aprobación de producción se configura en GitHub, en
el environment `produccion`. Declararlo en YAML vincula el job con esa protección.
El ruleset `proteger-main` exige un PR y el check `CI`, sin actores autorizados para omitirlo.

Hay que tomar en cuenta que los ambientes del laboratorio son contenedores ejecutados en runners temporales de GitHub
Actions. Staging y producción usan jobs y configuración separados, al finalizar el job, la instancia no queda publicada como un servicio permanente. Las tareas también se pierden al reiniciar porque se almacenan en memoria.

## 3. Etapas y decisiones

| Etapa o job | Qué hace | Qué lo dispara | Decisión técnica y alternativa descartada |
|---|---|---|---|
| CI: instalar dependencias | Prepara Python 3.12 e instala `requirements-dev.txt`, que incluye las dependencias de la aplicación. | PR, push a `main` o ejecución manual. | Se fijan las versiones de las dependencias declaradas y se usa caché de pip para acelerar descargas. La caché no sustituye la instalación. |
| CI: lint y build | Ejecuta `ruff check .`, compila el paquete e importa y crea la aplicación. | Tras instalar dependencias. | Se detectan errores antes de empaquetar; no se considera suficiente que la aplicación arranque en la computadora local. |
| CI: pruebas y reporte | Ejecuta [pruebas.sh](../scripts/pruebas.sh), genera JUnit y exige cobertura mínima de 80 %. Publica `reporte-pruebas`. | Tras lint y build aprobados. | Las pruebas y la cobertura son gates: un error detiene el flujo. `if: always()` intenta conservar el reporte aun cuando fallen las pruebas. |
| `empaquetar` | Construye y publica `ghcr.io/garze05/lab-api-tareas:<SHA>` con `APP_VERSION` y metadatos OCI. | CI aprobado y evento distinto de PR. | Se identifica el artefacto por commit y se construye una sola vez, evitando promover una imagen ambigua con `latest` o reconstruirla por ambiente. |
| `staging` | Ejecuta el contenedor, espera estado `healthy` y aplica smoke test con el SHA esperado. | Imagen publicada. | Se prueba la imagen construida, además del código del runner. El fallo impide la promoción a producción. |
| `produccion` | Ejecuta la misma imagen y repite health check y smoke test con su configuración de ambiente. | Staging aprobado y aprobación del environment. | Se conserva una decisión humana antes de promover el artefacto ya probado. |
| Logs y resumen | Guarda logs del contenedor y escribe commit, imagen, enlace de ejecución y estado en `GITHUB_STEP_SUMMARY`. | Al terminar cada despliegue, incluso si falla. | `if: always()` conserva evidencia para diagnosticar fallos en lugar de depender solo del resultado verde o rojo. |
| `rollback` | Valida un SHA de 40 caracteres, descarga su imagen existente y la prueba en staging. | Ejecución manual del [workflow Rollback](../.github/workflows/rollback.yml). | Reutiliza una versión publicada sin reconstruirla. La recuperación actual es manual y se limita a staging. |

El [Dockerfile](../Dockerfile) usa `python:3.12-slim`, instala las dependencias antes de copiar
el código para aprovechar las capas, ejecuta Gunicorn con un usuario sin privilegios e incluye
un `HEALTHCHECK` sobre `/health`. El contexto excluye configuración local, pruebas y archivos
innecesarios mediante [.dockerignore](../.dockerignore).

El [smoke test](../scripts/smoke.sh) exige `/health` con estado `ok`, consulta `/version` y
compara su versión con `VERSION_ESPERADA`; también verifica que `/tareas` responda sin error
HTTP. Actualmente no comprueba escrituras, autenticación ni el nombre del ambiente desplegado.

## 4. Configuración, variables y secretos

Los valores de los secretos se administran en GitHub. El reporte y el repositorio documentan
sus nombres y usos, sin incluir credenciales.

| Nombre | Tipo (variable o secreto) | Environment | Para qué sirve |
|---|---|---|---|
| `APP_ENV` | Variable de environment | `staging` y `produccion` | Se inyecta al contenedor y la API informa el ambiente en `/version`. |
| `API_TOKEN` | Secreto de environment | `staging` y `produccion` | Protege `POST /tareas` y `PATCH /tareas/<id>/hecha`; se pasa al arrancar el contenedor. |
| `APP_VERSION` | Argumento de build y variable de la imagen | Imagen compartida por ambos ambientes | Se fija con el SHA del commit durante la construcción y permite comprobar la versión desplegada. |
| `VERSION_ESPERADA` | Variable del paso de smoke test | Staging, producción y rollback | Contiene el SHA que debe devolver `/version`; en rollback procede del input `sha`. |
| `GITHUB_TOKEN` | Token automático de GitHub Actions | Según permisos de cada job | Permite acceder al repositorio e iniciar sesión en GHCR. No se configura como un token personal en el código. |

Se verificó que ambos environments tienen la variable `APP_ENV` y el secreto `API_TOKEN`.
Los tokens de la API deben mantenerse separados por ambiente; la API de GitHub permite
comprobar los nombres de los secretos, pero no leer ni comparar sus valores.
CI no recibe `API_TOKEN`; los jobs de despliegue lo obtienen del environment correspondiente.
La aprobación obligatoria está configurada en `produccion` y se verificó su aprobación en la
ejecución del cambio final.

Los permisos del `GITHUB_TOKEN` se limitan por job:

| Job | Permisos declarados | Justificación |
|---|---|---|
| `ci` | `contents: read` | Obtener el código para validarlo, sin modificar el repositorio ni publicar imágenes. |
| `empaquetar` | `contents: read`, `packages: write` | Obtener el código y publicar la imagen en GHCR. |
| `staging` y `produccion` | `contents: read`, `packages: read` | Obtener el script de smoke test y descargar la imagen existente. |
| `rollback` | `contents: read`, `packages: read` | Obtener el script y descargar la imagen del SHA solicitado. |

El permiso base del workflow es `contents: read`. Los secretos se pasan mediante `env:`;
el login de Docker usa `--password-stdin`. La aplicación registra si el token está configurado,
sin imprimirlo. El workflow principal todavía no rechaza un `API_TOKEN` vacío antes de arrancar
el contenedor; este límite se incluye entre las mejoras pendientes.

## 5. Evidencia

| Evidencia | Enlace |
|---|---|
| Ejecución completa en verde (con aprobación de producción) | [CI/CD del merge del PR #26](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532). Los cuatro jobs terminaron correctamente y `produccion` recibió aprobación. |
| Imagen en GHCR con el tag del SHA | [Paquete lab-api-tareas](https://github.com/garze05/Lab-Api-Tareas/pkgs/container/lab-api-tareas), identificado por `cba7d2c60faa55a407b2ea069813ee0299a7d75b`. El [job de empaquetado](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/job/147130756794) confirma la construcción y el push de ese tag. |
| Ejecución con un fallo detenido por el pipeline | [Quality gate de Ruff en el PR #24](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47743988134/job/146381469274?pr=24). El diagnóstico se desarrolla en la sección 6. |
| Ejecución del rollback | [Rollback manual aprobado en staging](https://github.com/garze05/Lab-Api-Tareas/actions/runs/45536016999/job/138942682216), conservado como evidencia del laboratorio de CD. |
| Pull request de un cambio que recorrió todo el flujo | [PR #26: marcar tareas como hechas](https://github.com/garze05/Lab-Api-Tareas/pull/26), integrado y desplegado en la ejecución completa enlazada arriba. |
| Pruebas y cobertura del cambio | [Job CI](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/job/147130563637): 28 pruebas aprobadas, cobertura de 100 % y artefacto `reporte-pruebas` con JUnit. |
| Logs y resumen de staging | [Job staging](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/job/147130885622) y [artefacto logs-staging](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/artifacts/16125096074). |
| Logs y resumen de producción | [Job produccion](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/job/147131048392) y [artefacto logs-produccion](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47963213532/artifacts/16124807482). |
| Protección de la integración | [Ruleset proteger-main](https://github.com/garze05/Lab-Api-Tareas/rules/27171230), activo y con `CI` como check obligatorio. |

La trazabilidad del cambio es:

- Commit de la funcionalidad: `5e3f5107ee4a449a481c17bc670e3bd27e8e107b`.
- PR: `#26`.
- Commit integrado y desplegado: `cba7d2c60faa55a407b2ea069813ee0299a7d75b`.
- Imagen: `ghcr.io/garze05/lab-api-tareas:cba7d2c60faa55a407b2ea069813ee0299a7d75b`.
- Digest publicado: `sha256:a04983c2a213922c3ee3b5f09828de1fa98e63f883f745485d1430547a1d3206`.
- Ejecución de promoción: `47963213532`, con la misma referencia de imagen en ambos ambientes.

Estos enlaces documentan el cambio funcional ya desplegado. Para cerrar la entrega, este
reporte debe integrarse a `main` y el tag `proyecto-final` debe crearse sobre el commit final
con su propia ejecución completa en verde y producción aprobada. El ZIP de Moodle se descarga
de ese tag. El nombre del tag en el encabezado identifica la entrega prevista, sin afirmar
que ya se haya creado durante la redacción del reporte.

## 6. Fallos diagnosticados

### Fallo real: un quality gate impide integrar código con errores de lint

**Síntoma:** en la [ejecución fallida del PR #24](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47743988134/job/146381469274?pr=24),
el paso de lint terminó con estos mensajes:

```text
I001 [*] Import block is un-sorted or un-formatted
F401 `os` imported but unused
Found 2 errors.
Process completed with exit code 1.
```

**Causa:** se introdujo intencionalmente `import os` sin utilizarlo y fuera del orden esperado
por la configuración de lint de esa prueba. Ruff lo detectó antes del build y de pytest.
Al fallar CI, las dependencias entre jobs impidieron continuar al empaquetado y despliegue.

**Corrección:** se eliminó el import introducido para el fallo intencional y se volvió a ejecutar
CI. La [ejecución posterior al merge del PR #24](https://github.com/garze05/Lab-Api-Tareas/actions/runs/47746985962)
terminó correctamente. El cambio funcional del PR #26 también pasó Ruff y las 28 pruebas.

**Control vigente:** `ruff check .` se ejecuta en cada PR, y el ruleset de `main` exige CI
aprobado antes del merge. El control evita que ese error llegue a la imagen desplegada.

En la ejecución fallida también apareció:

```text
No files were found with the provided path: reportes/. No artifacts will be uploaded.
```

Fue una consecuencia del fallo anterior: pytest no llegó a ejecutarse y no generó JUnit.
`if: always()` hizo que se intentara publicar el reporte, pero no lo crea si las pruebas no
arrancan. Los logs del job permiten identificar el primer error y no confundirlo con la
causa secundaria de la publicación fallida.

Los [diagnósticos operativos](diagnostico-logs.md) complementan esta evidencia con tres casos
del laboratorio: un paquete mal copiado en la imagen, una versión distinta de la esperada y
producción sin token efectivo. La espera del health check y la comparación del SHA en el smoke
test atienden los dos primeros tipos de fallo. Para el tercero todavía falta exigir un token
no vacío y probar la autenticación en la instancia desplegada.

## 7. Mejoras pendientes

| Mejora | Riesgo que atiende |
|---|---|
| Rechazar el despliegue si `API_TOKEN` está vacío y ampliar el smoke test con un intento sin token y otro autorizado. | Una instancia puede estar sana y mostrar el SHA correcto, pero aceptar escrituras sin autenticación por un secreto ausente. |
| Comprobar el ambiente esperado y la operación de marcar tareas como hechas en el smoke test. | Las pruebas de Flask validan la lógica, pero el smoke actual no ejercita la funcionalidad nueva ni toda la configuración del contenedor desplegado. |
| Fijar las acciones externas y la imagen base a referencias inmutables, y promover imágenes por digest. | Un tag de acción, imagen base o paquete puede cambiar de contenido; el SHA del commit aporta trazabilidad, pero el tag del paquete no impide su sobrescritura. |
| Extender el rollback a producción con aprobación y validación posterior; revisar el resumen del rollback, que consulta `env.imagen` aunque la variable se define como `IMAGEN`. | El workflow actual solo demuestra recuperación en staging y esa referencia no coincide en mayúsculas con la variable definida. |
| Incorporar almacenamiento persistente y un destino de despliegue permanente si se utiliza fuera del laboratorio. | Los runners son temporales y los datos en memoria se pierden con el proceso. |
| Conservar evidencia de entrega fuera del plazo de retención de los artefactos de Actions. | Los enlaces de los artefactos dejan de permitir su descarga cuando estos expiran. |

## 8. Uso de herramientas de IA

- OpenAI Codex: apoyo para analizar riesgos del proceso manual y revisar el mapa de estrategia CI/CD.
- OpenAI Codex: revisión del análisis de los tres casos de logs operativos y ayuda con la redacción.
- OpenAI Codex: implementación del endpoint para marcar tareas como hechas, pruebas automatizadas y documentación del cambio del PR #26.
- OpenAI Codex: revisión del workflow y consulta de ejecuciones, aprobación de producción, nombres de configuración y logs para completar este reporte técnico.
