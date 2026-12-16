# Benchmark de paralelismo en la L4

Script: `bench_parallel.py`. 4 chats simultáneos, 2 turnos, 400 tokens de salida, thinking off.
Config común: `iq3s-abliterated`, `CONTEXT_LEN=262144`, KV `int8`, visión on, Strata 0.2.32 / engine 0.1.81.

## 2026-12-15: `STRATA_PARALLEL=4`, `STRATA_BATCH_MTP=0`, KV residente + slots elásticos + atención fusionada

10.240/10.240 expertos en VRAM, 2.037 MiB libres tras la carga. Columnas "por chat" en orden de chat.

| Corrida | Caso | TTFT (s) | Decode por chat (tok/s) | Total (tok/s, con lectura) |
| --- | --- | --- | --- | --- |
| en frío | 1 chat corto | 1.1 | 26.9 | 25.2 |
| en frío | 4 × 1K, turno 1 | 55.4 / 17.1 / 33.0 / 45.5 | 19.0 / 6.8 / 9.2 / 12.9 | 20.9 |
| en frío | 4 × 1K, turno 2 | 2.3 / 2.7 / 1.6 / 1.9 | 23.0 / 23.5 / 22.2 / 22.6 | 81.5 |
| en frío | 4 × 12-18K, turno 1 | 124.2 / 90.0 / 48.0 / 154.1 | 17.5 / 14.8 / 12.6 / 68.9 | 10.0 |
| en frío | 4 × 12-18K, turno 2 | 1.8 / 2.3 / 2.7 / 1.5 | 32.2 / 33.5 / 34.6 / 31.4 | 112.2 |
| caliente | 1 chat corto | 1.6 | 62.8 | 50.3 |
| caliente | 4 × 1K, turno 1 | 21.8 / 14.8 / 27.6 / 9.0 | 20.9 / 15.3 / 30.1 / 12.6 | 39.1 |
| caliente | 4 × 1K, turno 2 | 1.4 / 1.0 / 1.8 / 2.1 | 29.7 / 28.9 / 30.4 / 31.0 | 106.9 |
| caliente | 4 × 12-18K, turno 1 | 12.1 / 45.0 / 101.1 / 58.8 | 16.1 / 10.3 / 74.1 / 14.0 | 15.0 |
| caliente | 4 × 12-18K, turno 2 | 2.2 / 1.8 / 2.7 / 1.3 | 31.9 / 31.1 / 33.5 / 30.1 | 109.1 |

Lectura de prompts de 12-18K según el motor: ~1.600 tok/s el primero (sin competencia), ~350-860 tok/s los
siguientes, con otros chats generando.

## 2026-12-15: igual que la anterior + `no-prefill-borrow=on`, `prefill=2048` (descartada)

921 MiB libres. Sin mejora: no se usa.

| Corrida | Caso | TTFT (s) | Decode por chat (tok/s) | Total (tok/s) | Pared (s) |
| --- | --- | --- | --- | --- | --- |
| caliente | 1 chat corto | 1.5 | 68.9 | 55.2 | 7.2 |
| caliente | 4 × 1K, turno 1 | 15.1 / 7.9 / 26.9 / 21.8 | 15.4 / 12.0 / 28.2 / 20.6 | 38.9 | 41.1 |
| caliente | 4 × 1K, turno 2 | 2.0 / 1.5 / 2.6 / 1.7 | 27.6 / 27.1 / 28.9 / 27.2 | 97.3 | 16.4 |
| caliente | 4 × 12-18K, turno 1 | 27.2 / 110.3 / 7.7 / 78.2 | 17.2 / 79.7 / 14.7 / 19.1 | 13.9 | 115.3 |
| caliente | 4 × 12-18K, turno 2 | 1.1 / 1.7 / 2.2 / 2.5 | 29.6 / 30.8 / 32.1 / 32.9 | 109.0 | 14.7 |

## 2026-12-15: `STRATA_PARALLEL=1` (default, `kv-resident=32768` elegido por Strata)

5.441 MiB libres.

| Corrida | Caso | TTFT (s) | Decode por chat (tok/s) | Total (tok/s) | Pared (s) |
| --- | --- | --- | --- | --- | --- |
| en frío | 1 chat corto | 1.1 | 52.7 | 46.2 | 8.7 |
| en frío | 4 × 1K, turno 1 | 35.4 / 11.3 / 45.1 / 20.5 | 71.0 / 65.6 / 78.0 / 68.7 | 31.9 | 50.2 |
| en frío | 4 × 1K, turno 2 | 6.9 / 12.8 / 1.2 / 18.6 | 74.6 / 76.0 / 77.0 / 83.0 | 68.4 | 23.4 |
| en frío | 4 × 12-18K, turno 1 | 51.9 / 62.5 / 38.2 / 11.4 | 97.3 / 79.2 / 75.0 / 78.3 | 23.7 | 67.6 |
| en frío | 4 × 12-18K, turno 2 | 17.6 / 6.5 / 12.1 / 1.6 | 84.9 / 79.8 / 83.8 / 92.1 | 71.9 | 22.3 |
| caliente | 1 chat corto | 1.4 | 78.7 | 61.7 | 6.5 |
| caliente | 4 × 1K, turno 1 | 18.6 / 6.9 / 1.5 / 13.0 | 82.6 / 73.8 / 82.9 / 81.0 | 68.3 | 23.4 |
| caliente | 4 × 1K, turno 2 | 1.1 / 18.1 / 12.5 / 6.8 | 76.3 / 78.0 / 78.4 / 78.0 | 68.8 | 23.3 |
| caliente | 4 × 12-18K, turno 1 | 7.0 / 29.1 / 40.6 / 19.9 | 83.4 / 78.4 / 77.8 / 90.1 | 35.0 | 45.7 |
| caliente | 4 × 12-18K, turno 2 | 6.7 / 12.3 / 17.6 / 1.5 | 79.2 / 86.2 / 78.6 / 87.2 | 70.5 | 22.7 |

Límites: una corrida en frío y una en caliente por config, thinking off, sin agentes reales ni `STRATA_BATCH_MTP=1`.

## Arranque en frío

2026-12-15/16, `iq3s-abliterated`, Strata 0.2.32, una corrida por variante. Segundos desde el inicio del bootstrap.

| Hito | **Modelo ya preparado (elegida)** | PLE en RAM, sin hashear | PLE en RAM, Strata hashea el modelo | PLE en disco |
| --- | --- | --- | --- | --- |
| Pesos descargados | 72 | 64 | 57 | ~119 |
| `strata launch` empieza a revisar los archivos | 78 | 72 | 68 | 194 |
| Modelo preparado | 84 | 169 | 256 | 351 |
| **Respondiendo** | **154** | 235 | 325 | 479 |

- Las tres primeras reusaron una VM, tras borrar modelo, Strata y motor. Antes de solapar etapas, el arranque tardaba unos
  11-12 min (estimado, sin marcas de tiempo).
- La segunda columna, repetida en una VM nueva, dio 253 s.
- La red varía: otra corrida con la PLE en disco tardó 691 s porque la descarga llevó 393 s.
- Nadie verifica el contenido de los archivos. Strata comparaba el shard abliterated con el SHA-256 del oficial, así que
  nunca coincidía y lo usaba igual. Verificarlo en segundo plano, mientras Strata carga, dio 252 s.

Con `PREPARED_REPO` se baja la copia que Strata arma para el motor, y un archivo hueco (64 MB del principio y 2 MB del
final, reales) en lugar del shard original: Strata solo mira su tamaño, el encabezado y los extremos. El bootstrap comprueba
antes que los sellos coincidan (si no, baja el original) y después que la copia no se haya rearmado. Respuestas correctas y
misma velocidad: prefill 2.300-2.500 tok/s, decode 102-135 tok/s.

Velocidad con la PLE en RAM (`--ple-io mmap`), sin un test idéntico con la PLE en disco:

| Carga | Resultado |
| --- | --- |
| 1 chat, 13-15K tokens | prefill 2.300-2.450 tok/s; decode 105-109 tok/s, y 120-135 en el segundo turno |
| 4 chats a la vez de 99-115K, 3 rondas, caché de 7 GB | rondas 2 y 3: >99,9% del prompt reusado, 89-129 tok/s por chat |

Con 4 chats de ese tamaño entran unos 3 en los 7 GB de RAM; el resto pasó al disco (~1,7 GB por chat) y volvió de ahí.

Límites medidos: la carga de los expertos lee del disco a ~378 MB/s, su máximo. Sin `PREPARED_REPO`, Strata además
escribe otra copia de 16 GB del modelo para el motor (~65 s). Modelo, copia y PLE suman ~54,5 GB: no entran todos en los 53 GB de RAM.

Probado sin mejora: sacar el shard original de la caché de páginas mientras se arma la copia. El relleno de 32 bytes no
puede quedar en la PLE: el motor exige su tamaño exacto, por eso se quita antes de que la abra.
