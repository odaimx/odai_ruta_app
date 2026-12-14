# Venta en Ruta (app Android para venta en ruta)

App Flutter del vendedor para trabajar **sin internet primero** contra Odoo 20 con `od_ruta_movil` y
`od_ruta_venta`. El contrato de la API está en `od_ruta_venta/docs/api_movil.md`.

## Qué hace esta versión (base)

- **Emparejar con QR.** El supervisor crea el celular en Odoo (Venta en ruta › Celulares) y muestra el QR
  `{url, db, codigo}`. La app lo canjea por el token del dispositivo, que vive solo en el almacén seguro de Android.
- **Varias bases en el servidor.** Antes de llamar a la API abre `/web/login?db=<base>` y usa esa cookie; la
  identidad viene del token (`Authorization: Bearer`).
- **PIN** validado sin señal (PBKDF2-SHA256 con sal, igual que Odoo); el PIN propio es de 6 números y no acepta
  seguidos ni repetidos. Desde la 5.ª falla cada intento espera más (1, 2, 5, 15 y 30 minutos); las fallas van a
  Odoo en el latido y la señal ya no las borra. Al máximo (10, o lo que diga Odoo) el celular queda bloqueado hasta
  que el supervisor lo desbloquee o le dé un PIN temporal. Se vuelve a pedir tras 5 minutos fuera de la app.
- **Base local cifrada** (SQLCipher) con la llave en el almacén seguro: lo que bajó (jornadas, catálogo, precios,
  facturas, motivos) y la **cola** de lo que hace el vendedor.
- **Cola idempotente.** Todo se guarda primero en el celular con un uuid y sube en orden. `rechazado` (regla de
  negocio) queda a la vista del vendedor; una falla técnica se reintenta y tras 5 veces queda para la oficina.
- **Permiso para trabajar sin señal.** Cada conexión renueva `trabajar_hasta`; vencido, la app deja consultar pero
  no vender. Si el reloj del celular se atrasa para estirar el permiso, tampoco vende.
- **Comandos del supervisor:** bloquear, desbloquear, resincronizar y borrar (sube lo pendiente y borra base,
  token y llave).
- **Bajada incremental:** catálogo y precios solo bajan si cambiaron.

## Pantallas del vendedor

- **Ruta:** clientes de la jornada, pendientes primero; buscador; lo que espera envío se marca "por enviar".
  Botón Cerrar jornada.
- **Cliente:** crédito ("Para vender", descontando lo pedido sin señal), saldo por cobrar, pedidos con sus líneas.
- **Pedido:** buscar o escanear (código de barras de pieza o de embalaje), carrito con embalajes, precio de la
  lista del cliente (el vendedor no lo cambia), contado o crédito, "Quiere factura", nota. Si pasa del crédito
  avisa; Odoo lo deja retenido. Al vender de contado: cambio y, si está activado, cobro como anticipo.
- **Cobro:** facturas abiertas (descontando cobros por enviar), forma de pago, monto, referencia. Con señal no
  deja cobrar de más; sin señal avisa que el excedente queda a favor del cliente.
- **Sin venta:** motivo y nota.
- **Ticket:** al guardar un pedido, cobro o devolución ofrece imprimirlo en la impresora térmica Bluetooth (58 u
  80 mm, según la ruta en Odoo) o compartir el PDF por WhatsApp. También desde el menú ⋮: "Tickets e impresora"
  (todos, con la impresora elegida, acentos sí o no y si se ofrece al guardar) y "Tickets del cliente" en su ficha.
  El ticket lo arma Odoo; sin señal se imprime uno **provisional** armado en el celular (dice "pendiente de folio")
  y por WhatsApp se manda como texto. Ya con el de Odoo, se reimprime sin señal.
- **En vivo:** con el seguimiento de Odoo, la app abierta y la jornada en ruta, la posición viaja en el latido cada
  los segundos que diga Odoo, para el panel "En vivo" de la oficina, junto con la batería del celular. Si la oficina
  activa "seguir en segundo plano", durante la jornada queda un aviso fijo y el recorrido sigue con la app minimizada;
  al cerrar la jornada el aviso se quita.
- **Sin señal confiable:** lo capturado sin señal lleva desde cuándo no hay comunicación, para que Odoo marque los
  "sin señal" de pocos minutos.
- **Actualización verificada:** el APK descargado se compara con la huella SHA-256 que manda Odoo antes de instalar.
- **Limpieza:** una vez al día se borra del celular lo que Odoo ya recibió hace más de 15 días.
- **Zona horaria:** la del celular va al emparejar y en cada latido; Odoo la usa para saber qué día es para el
  vendedor.

Todo se guarda primero en el celular. Lo que se captura sin comunicación reciente con Odoo va marcado
`sin_senal` (Odoo no lo rechaza por crédito ni por cobrar de más; lo deja para la oficina).

Aún no: combos (se venden desde la pantalla web), datos fiscales desde el celular, mapa y GPS.

## Compilar

GitHub Actions (`.github/workflows/apk.yml`) revisa, prueba y compila el APK en cada cambio; se descarga desde la
pestaña Actions › la corrida › Artifacts. No hace falta instalar nada en la PC.

Para firmar como entrega, agregue los secretos `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS` y `ANDROID_KEY_PASSWORD`. Sin ellos se firma con la llave de depuración (solo para probar).

En local: `flutter pub get`, `flutter test`, `flutter build apk --release`. En modo depuración se permite
`http://`; el APK de entrega exige `https://`.

## Versiones publicadas

Cada versión nueva se publica sola en **Releases** (https://github.com/odaimx/odai_ruta_app/releases) al entrar a `main`, con el APK firmado y su huella SHA-256; para publicar otra, súbale el número en `pubspec.yaml`. La 1.0.22 está en la carpeta `apk/`.

| Versión | Fecha | Notas |
|---|---|---|
| 1.0.34 | 2026-12-14 | La API del servidor pasa a `/od_ruta_movil/v1` (los módulos de Odoo se llaman `od_`). Requiere Venta en ruta 20.0.1.22.0 con los módulos `od_`; no funciona con servidores que aún tengan los `odai_`. |
| 1.0.33 | 2026-12-12 | La existencia que se muestra y el tope de kits al pedir son el mismo número: el del almacén del que sale el pedido (el de la ruta; si vende a bordo, el a bordo), menos lo vendido sin subir. Requiere Venta en ruta 20.0.1.19.1. |
| 1.0.32 | 2026-12-11 | Sin marca propia: el logo de la cabecera y del PIN es el de la empresa de Odoo (ícono genérico si no tiene o antes de emparejar), el pie dice "Derechos reservados © <empresa>" y la app se llama "Venta en Ruta" (ícono de camión). Pedido: cada producto muestra su existencia en el almacén de la ruta (ya descontado lo vendido sin subir) y el kit sigue con "Alcanza para"; al tocar el nombre o la foto se ve la referencia, la existencia, los componentes del kit, la descripción corta y las notas internas. Requiere Venta en ruta 20.0.1.19.0. |
| 1.0.31 | 2026-12-10 | Si Odoo no tiene el módulo de crédito (manda `credito.activo: false`), la ficha y el pedido no muestran nada de crédito: sin "Disponible", "Sin límite" ni motivos; el cliente nuevo de ruta sigue "Solo de contado". |
| 1.0.30 | 2026-12-10 | PIN: espera creciente, las fallas van a Odoo y al máximo bloquea hasta que el supervisor libere; PIN propio de 6 números. Ticket provisional sin señal (impreso o por WhatsApp en texto). Batería en el latido. Seguir en segundo plano con aviso fijo si la oficina lo activa. "Sin señal" con desde cuándo. APK verificado con SHA-256. Limpieza diaria de la cola. Requiere Venta en ruta 20.0.1.14.0. |
| 1.0.29 | 2026-12-10 | Ticket de pedido, cobro y devolución: imprimir en impresora térmica Bluetooth (58 u 80 mm) o compartir el PDF por WhatsApp; se reimprime sin señal. Posición en vivo en el latido para el panel "En vivo" de Odoo. La zona horaria del celular va a Odoo. Requiere Venta en ruta 20.0.1.13.0. |
| 1.0.28 | 2026-12-06 | El logo de ODAI de la cabecera solo en el inicio; las demás pantallas usan ese espacio para el título. |
| 1.0.27 | 2026-12-06 | Pedido: al bajar con "−" una variante a 0, la tarjeta ya no salta a otra variante del pedido (el siguiente "−" la restaba). Cabecera sin logo en el pedido; "Ficha del cliente" en la ficha; logo de la cabecera y del PIN más chicos, con el triángulo de la A en azul cielo. PIN: renglón en blanco entre la cita y el autor; "Escribe tu PIN" y círculos más abajo. |
| 1.0.26 | 2026-12-06 | PIN: la flecha (otra cita) más chica, a la altura del autor; sin tres puntos. Qué ver (citas, proverbios, frases o todas) se elige en el menú ⋮ del inicio. |
| 1.0.25 | 2026-12-06 | Pantalla del PIN: sin barra de avance, el PIN y el teclado más arriba; la cita usa todo el ancho, el autor a la derecha y debajo la flecha (izquierda) y los tres puntos (derecha). |
| 1.0.24 | 2026-12-06 | Pantalla del PIN: menú para ver citas bíblicas, proverbios, frases o todas (una nueva en cada entrada) y más espacio para el texto; listas de sabor/tamaño del pedido ya no se ven cortadas. |
| 1.0.23 | 2026-12-01 | Salir con otra ruta desde el inicio (vendedor con varias rutas; necesita Venta en ruta 20.0.1.7.0). |
| 1.0.22 | 2026-11-30 | `apk/odai-ruta-1.0.22.apk`, APK de producción. |

Para instalar en los celulares: Venta en ruta › Celulares › Versiones de la app › subir el APK (siempre firmado con la
misma llave, o Android no deja instalarlo encima).
