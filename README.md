# VozMeet 2.0 (Swift)

Reescritura en Swift/SwiftUI de VozMeet: transcripción local de reuniones, identificación de voces por nombre
y exportación para NotebookLM. Decisiones y reglas: `TRASPASO_VozMeet2.md` (carpeta iCloud `VozMeet V2.0`).

## Estructura

| Carpeta | Contenido |
|---|---|
| `Bench/` | Paquete Swift `vmbench`: herramienta de medición de la Etapa 1 |
| `Scripts/` | Utilidades |
| `Docs/` | Notas técnicas |
| `App/` | App SwiftUI (Etapa 3) |

Modelos: `~/Library/Application Support/VozMeet2/Models` (nunca en git ni en iCloud).

## Medición (Etapa 1)

```bash
cd Bench
swift build
swift run vmbench models            # descarga y verifica todos los modelos
swift run vmbench models whisper-turbo
```

Dependencias fijadas: FluidAudio 0.18.6 (Apache-2.0; modelos CC-BY-4.0) y argmax-oss-swift / WhisperKit 1.1.1 (MIT).
