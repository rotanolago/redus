---
name: human-auditable-refactor
description: Revisa y refactoriza código para que una persona pueda entenderlo y auditarlo con facilidad, conservando el comportamiento. Úsala al pedir código limpio, reducir duplicación, simplificar flujos o mejorar mantenibilidad; no sustituye una revisión de vulnerabilidades.
---

# Refactorización auditable por humanos

## Objetivo y alcance

Trabaja sobre el alcance solicitado: $ARGUMENTS. Si no está definido, identifica
los componentes relevantes y confirma los límites antes de editar. El resultado
debe ser más fácil de seguir, no simplemente más corto ni más abstracto.

Conserva el comportamiento público, la interfaz y los contratos existentes.
No añadas funcionalidades, dependencias, migraciones, despliegues o commits
como parte de una limpieza sin autorización.

## Procedimiento

1. Revisa las instrucciones del repositorio y el estado de Git. Respeta las
   modificaciones ajenas. Excluye dependencias, código generado, imágenes,
   archivos compilados, secretos y bases de datos del ámbito de edición.
2. Lee el flujo completo antes de cambiarlo: entrada, autorización, consultas,
   transacción, efectos secundarios, respuesta y pruebas relevantes.
3. Establece una línea base con las comprobaciones existentes. Distingue los
   fallos anteriores de los introducidos por la refactorización.
4. Selecciona mejoras concretas con una razón comprobable: duplicación real,
   anidamiento que oculta decisiones, responsabilidades mezcladas o nombres
   que obligan a deducir la intención. Deja intacto lo que ya sea claro.
5. Aplica cambios pequeños y coherentes. Revisa el diff como una persona que
   no conoce la implementación. Cada extracción debe ahorrar esfuerzo de
   comprensión, no exigir saltar entre archivos para entender una operación.
6. Ejecuta las pruebas afectadas y las comprobaciones de formato y compilación.
   Tras integrar cambios independientes, ejecuta el conjunto completo.

## Criterios de código

- Usa nombres del dominio y condiciones explícitas. Prefiere funciones con
  una responsabilidad reconocible y cláusulas de guarda cuando aclaren casos.
- Mantén visibles las comprobaciones de acceso y los límites de transacción.
  No escondas autorización o escrituras detrás de helpers aparentemente puros.
- Separa cálculo, persistencia y notificación cuando exista una frontera útil;
  conserva el orden de los efectos y las garantías ante errores.
- Extrae código compartido cuando tenga el mismo significado, no solo una forma
  parecida. Evita helpers genéricos con múltiples modos, banderas o callbacks
  que hagan menos evidente el flujo.
- Conserva contratos, respuestas de error, validaciones y orden de resultados.
  No cambies semántica de forma accidental al simplificar ramas.
- No reorganices ni reformatees archivos ajenos al cambio. No elimines APIs
  sin comprobar sus consumidores.
- Comenta únicamente decisiones o invariantes que el código no pueda expresar
  con claridad. No añadas comentarios que repitan las instrucciones.

## Invariantes de Redus

- Mantén el aislamiento por familia, la aprobación de miembros, la caducidad
  de sesiones y la revocación al cerrar sesión.
- Los participantes que entran a un grupo no acceden a mensajes anteriores
  a su límite de historial, incluidas las fotos y los estados de lectura.
- No adelantes eventos PubSub a una escritura que todavía pueda fallar.
  Mantén distintos los eventos de mensajes, no leídos y recibos.
- Un mensaje guardado no equivale a recibido: la recepción exige confirmación
  del cliente autorizado. La lectura conserva la comprobación de visibilidad.
  En grupos, las marcas dobles esperan a todos los destinatarios elegibles.
- Mantén los marcadores de lectura/recepción monotónicos e idempotentes.
- Preserva CSRF, validación de subidas, acceso privado a medios y avisos push
  genéricos. Usa las bibliotecas criptográficas existentes sin alterar sus
  algoritmos o protecciones.
- Conserva accesibilidad, navegación por teclado, movimiento reducido,
  fechas locales y preferencias de tema.

## Validación en este repositorio

Usa primero los selectores de prueba que cubran el cambio. Para la integración:

```sh
mix test
node --test test/js/*.mjs
mix compile --warnings-as-errors
mix format --check-formatted
mix assets.build
git --no-pager diff --check
```

No instales herramientas si las existentes bastan. Añade pruebas únicamente
para los riesgos del cambio, no para repetir constantes o detalles triviales.
No borres ni recrees bases de datos para conseguir pruebas verdes. Si delegas
trabajo independiente, evita solapar archivos y usa particiones de prueba
distintas mediante `MIX_TEST_PARTITION`.

## Entrega

Resume qué se revisó, qué cambió y por qué facilita la revisión humana, qué
contratos se preservaron y qué comprobaciones se ejecutaron. Distingue lo
revisado sin cambios de lo refactorizado. Declara los límites y los problemas
pendientes; no prometas ausencia total de errores ni de vulnerabilidades.
