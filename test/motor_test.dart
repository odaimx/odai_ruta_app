import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:odai_ruta/src/almacen.dart';
import 'package:odai_ruta/src/api.dart';
import 'package:odai_ruta/src/base_local.dart';
import 'package:odai_ruta/src/motor.dart';
import 'package:odai_ruta/src/pin.dart';
import 'package:odai_ruta/src/ticket.dart';
import 'package:odai_ruta/src/ubicacion.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Un Odoo de mentira con las mismas respuestas que odai_ruta_movil.
class OdooFalso {
  bool conSenal = true;
  String estado = 'activo';
  List<Map<String, Object?>> comandos = [];
  final recibidas = <String, Map>{};
  final llamadas = <String>[];
  Map<String, Object?>? ultimoLatido;
  Map<String, Object?>? ultimaBajada;
  String catalogoMarca = 'm1';
  String versionImagen = '';
  String? cookie;
  Map<String, Object?>? emparejarCuerpo;
  int posicionCada = 0;
  Map<String, Object?>? ultimoTicket;

  late final cliente = MockClient((peticion) async {
    if (!conSenal) throw http.ClientException('sin red');
    final ruta = peticion.url.path;
    if (ruta == '/web/login') {
      return http.Response('', 303, headers: {'set-cookie': 'session_id=abc123; Path=/; HttpOnly'});
    }
    llamadas.add(ruta.split('/').last);
    cookie = peticion.headers['Cookie'];
    final cuerpo = jsonDecode(peticion.body) as Map<String, Object?>;
    final autorizado = peticion.headers['Authorization'] == 'Bearer tok';
    Map<String, Object?> json(Object o, [int s = 200]) => {'_': o, '_s': s};
    Map<String, Object?> r;
    switch (ruta.split('/').last) {
      case 'emparejar':
        emparejarCuerpo = cuerpo;
        r = cuerpo['codigo'] == 'bueno'
            ? json({
                'token': 'tok',
                'dispositivo_id': 7,
                'usuario': {'id': 5, 'nombre': 'Vendedor Uno'},
                'empresa': {'id': 1, 'nombre': 'Odai'},
                'pin': {'sal': '00112233445566778899aabbccddeeff',
                  'hash': pbkdf2Sha256Hex('4821', '00112233445566778899aabbccddeeff', 1000), 'iteraciones': 1000},
              })
            : json({'error': {'codigo': 'datos', 'mensaje': 'El código no es válido.'}}, 400);
      case 'latido':
        ultimoLatido = cuerpo;
        r = !autorizado
            ? json({'error': {'codigo': 'token_invalido', 'mensaje': 'Ya no autorizado'}}, 401)
            : json({
                'servidor': '2026-11-09 18:00:00',
                'estado': estado,
                'trabajar_hasta': estado == 'activo' ? '2026-11-12 18:00:00' : false,
                'comandos': comandos,
                'pin': {'sal': '00112233445566778899aabbccddeeff',
                  'hash': pbkdf2Sha256Hex('4821', '00112233445566778899aabbccddeeff', 1000), 'iteraciones': 1000},
                'licencia': {'nivel': 'ok', 'mensaje': ''},
                'version_minima': '1.0.0',
                'posicion_cada_s': posicionCada,
              });
      case 'subir':
        final resultados = <Map>[];
        for (final op in (cuerpo['operaciones'] as List).cast<Map>()) {
          final uuid = op['uuid'] as String;
          if (recibidas.containsKey(uuid)) {
            resultados.add({...recibidas[uuid]!, 'estado': 'repetido', 'estado_original': recibidas[uuid]!['estado']});
            continue;
          }
          final datos = op['datos'] as Map;
          final res = datos['falla'] == 'regla'
              ? {'uuid': uuid, 'estado': 'rechazado', 'mensaje': 'Sin crédito', 'resultado': {}}
              : datos['falla'] == 'tecnica'
                  ? {'uuid': uuid, 'estado': 'error', 'mensaje': 'Falla', 'resultado': {}}
                  : {'uuid': uuid, 'estado': 'hecho', 'mensaje': '', 'resultado': {'id': 1}};
          if (res['estado'] != 'error') recibidas[uuid] = res;
          resultados.add(res);
        }
        r = json({'resultados': resultados});
      case 'bajar':
        ultimaBajada = cuerpo;
        final desde = (cuerpo['desde'] as Map?) ?? {};
        r = json({
          'jornadas': [
            {'jornada': {'id': 3, 'ruta': 'Ruta Norte', 'fecha': '2026-11-10'}, 'visitas': [],
              'config': {'imagenes': versionImagen.isNotEmpty}}
          ],
          'catalogo': desde['catalogo'] == catalogoMarca
              ? null
              : [{'id': 1, 'name': 'Refresco', 'imagen': versionImagen}, {'id': 2, 'name': 'Agua', 'imagen': ''}],
          'listas': {},
          'iva': {},
          'visita_lista': {},
          'facturas': {},
          'motivos': [],
          'marcas': {'catalogo': catalogoMarca, 'precios': 'p1'},
        });
      case 'ticket':
        ultimoTicket = cuerpo;
        r = json({
          'tipo': cuerpo['tipo'],
          'id': cuerpo['id'],
          'nombre': 'PV-0001.pdf',
          'ancho': 32,
          'papel_mm': 58,
          'texto': ['ODAI', 'Pedido PV/0001', 'Total \$100.00', 'Entregó        Recibió'],
          if (cuerpo['pdf'] == true) 'pdf': base64Encode([37, 80, 68, 70]),
        });
      case 'pin':
        r = json({'pin': {'sal': cuerpo['sal'], 'hash': cuerpo['hash'], 'iteraciones': 1000, 'temporal': false}});
      case 'solicitar_pin':
        r = json({'mensaje': 'Aviso enviado'});
      case 'imagenes':
        r = json({
          'imagenes': {
            for (final id in (cuerpo['ids'] as List).cast<int>())
              if (id == 1) '$id': {'b64': base64Encode([1, 2, 3]), 'tipo': 'image/png', 'version': versionImagen}
          }
        });
      default:
        r = json({}, 404);
    }
    return http.Response(jsonEncode(r['_']), r['_s'] as int, headers: {'content-type': 'application/json'});
  });
}

void main() {
  sqfliteFfiInit();
  late OdooFalso odoo;
  late AlmacenEnMemoria almacen;
  late DateTime ahora;

  Motor nuevoMotor() => Motor(
        almacen: almacen,
        abrirBase: (_) async {
          final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
              options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false));
          return BaseLocal(db);
        },
        crearApi: (url, db, token) => Api(url: url, db: db, token: token, cliente: odoo.cliente),
        reloj: () => ahora,
      );

  const qr = '{"url": "https://demo.odai.lat/", "db": "pruebas_ruta", "codigo": "bueno"}';

  setUp(() {
    odoo = OdooFalso();
    almacen = AlmacenEnMemoria();
    ahora = DateTime.utc(2026, 11, 9, 18);
  });

  test('QR exige https y el código bueno', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    expect(motor.emparejado, isFalse);
    expect(DatosQr.leer('{"url": "http://x.com/", "db": "", "codigo": "c"}').url, 'https://x.com',
        reason: 'Fuera de desarrollo, http:// se cambia a https://');
    expect(() => motor.emparejar('{"url": "ftp://x.com", "db": "", "codigo": "bueno"}'), throwsA(isA<ApiError>()));
    expect(() => motor.emparejar('hola'), throwsA(isA<ApiError>()));
    // El mensaje de activación que manda el supervisor por WhatsApp o Telegram.
    final mensaje = DatosQr.leer('Activación de ODAI Ruta para Juan\nServidor: https://odoo.ejemplo.mx\n'
        'Base: pruebas_ruta\nCódigo: K7QM-4P2X-9RTW\nSirve una sola vez y vence a las 16:30.');
    expect([mensaje.url, mensaje.db, mensaje.codigo], ['https://odoo.ejemplo.mx', 'pruebas_ruta', 'K7QM-4P2X-9RTW']);
    await expectLater(motor.emparejar(qr.replaceFirst('bueno', 'malo')), throwsA(isA<ApiError>()));
    expect(motor.emparejado, isFalse);
  });

  test('empareja, elige la base con la cookie, baja y desbloquea con PIN', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(motor.emparejado, isTrue);
    expect(almacen.datos[Claves.token], 'tok');
    expect(odoo.cookie, 'session_id=abc123');
    expect(motor.nombreVendedor, 'Vendedor Uno');
    expect(motor.puedeVender, isTrue);
    expect((await motor.dato('jornadas')) as List, hasLength(1));
    expect(await motor.desbloquear('1111'), isFalse);
    expect(motor.intentosPin, 1);
    expect(await motor.desbloquear('4821'), isTrue);
    // Bajada incremental: manda la marca y conserva el catálogo que ya tenía
    await motor.sincronizar();
    expect((odoo.ultimaBajada!['desde'] as Map)['catalogo'], 'm1');
    expect((await motor.dato('catalogo')) as List, hasLength(2));
    // Una marca sin su dato (la app anterior recibía las frases pero no las guardaba) no se manda: Odoo las
    // vuelve a enviar.
    await motor.base!.escribir('marcas', {'catalogo': 'm1', 'precios': 'p1', 'frases': 'f1'});
    await motor.sincronizar();
    expect((odoo.ultimaBajada!['desde'] as Map).containsKey('frases'), isFalse);
    expect((odoo.ultimaBajada!['desde'] as Map)['catalogo'], 'm1');
  });

  test('PIN equivocado: espera creciente, la señal no lo borra y al máximo Odoo decide', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    for (var i = 0; i < maxIntentosPin; i++) {
      expect(await motor.desbloquear('0000'), isFalse);
    }
    expect(motor.esperaPin, const Duration(minutes: 1));
    expect(await motor.desbloquear('4821'), isFalse, reason: 'Durante la espera no deja intentar (ni el correcto)');
    expect(motor.intentosPin, maxIntentosPin, reason: 'El intento en espera no cuenta');
    await motor.sincronizar();
    await motor.sincronizar();
    expect(odoo.ultimoLatido!['pin_fallas'], maxIntentosPin, reason: 'Odoo se entera de las fallas');
    expect(motor.intentosPin, maxIntentosPin, reason: 'La señal ya no borra las fallas');
    ahora = ahora.add(const Duration(minutes: 1, seconds: 1));
    expect(await motor.desbloquear('0000'), isFalse);
    expect(motor.esperaPin, const Duration(minutes: 2));
    // Sigue fallando hasta el máximo: queda bloqueado y ya no deja intentar.
    while (!motor.bloqueoPin) {
      ahora = ahora.add(const Duration(minutes: 31));
      await motor.desbloquear('0000');
    }
    expect(motor.intentosPin, pinFallasMaxPorOmision);
    ahora = ahora.add(const Duration(hours: 5));
    expect(await motor.desbloquear('4821'), isFalse);
    // El supervisor lo desbloquea en Odoo: llega el comando y vuelve a dejar intentar.
    odoo.comandos = [{'id': 9, 'tipo': 'desbloquear'}];
    await motor.sincronizar();
    await motor.sincronizar();
    expect(motor.bloqueoPin, isFalse);
    expect(await motor.desbloquear('4821'), isTrue);
    expect(motor.intentosPin, 0);
  });

  test('espera tras fallas de PIN', () {
    expect([for (var f = 0; f <= 10; f++) esperaTrasFallas(f).inMinutes], [0, 0, 0, 0, 0, 1, 2, 5, 15, 30, 30]);
    expect(pinFacil('123456'), isTrue);
    expect(pinFacil('777777'), isTrue);
    expect(pinFacil('492817'), isFalse);
  });

  test('la señal vuelve a verde sola cuando regresa la conexión', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(motor.conSenal, isTrue);
    odoo.conSenal = false;
    await motor.sincronizar();
    expect(motor.conSenal, isFalse);
    await motor.revisarSenal();
    expect(motor.conSenal, isFalse, reason: 'Sigue sin señal');
    odoo.conSenal = true;
    await motor.revisarSenal();
    expect(motor.conSenal, isTrue, reason: 'Sin presionar Sincronizar');
  });

  test('sin señal la cola guarda, y al volver sube sin duplicar', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    odoo.conSenal = false;
    final a = await motor.registrar('pedido', {'visita_id': 1});
    await motor.registrar('pedido', {'visita_id': 2, 'falla': 'regla'});
    await motor.registrar('cobro', {'visita_id': 2, 'falla': 'tecnica'});
    await motor.sincronizar();
    expect(motor.pendientes, 3);
    expect(motor.ultimoError, contains('Sin señal'));
    odoo.conSenal = true;
    await motor.sincronizar();
    expect(odoo.recibidas.keys, contains(a));
    expect((await motor.cola!.buscar(a))!.estado, EstadoCola.hecho);
    final revisar = await motor.cola!.porRevisar();
    expect(revisar.map((o) => o.mensaje), ['Sin crédito']);
    expect(motor.pendientes, 1, reason: 'La falla técnica se reintenta después');
    // Cada operación lleva su uuid también dentro de los datos (Odoo lo usa para no duplicar)
    expect((await motor.cola!.buscar(a))!.datos['uuid'], a);
    // Tras cinco fallas técnicas queda para la oficina
    for (var i = 0; i < 5; i++) {
      await motor.sincronizar();
    }
    expect(motor.pendientes, 0);
    expect((await motor.cola!.porRevisar()).length, 2);
  });

  test('sin conectarse más allá del permiso no vende; reloj atrasado tampoco', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(motor.puedeVender, isTrue);
    ahora = DateTime.utc(2026, 11, 13);
    expect(motor.puedeVender, isFalse);
    expect(() => motor.registrar('pedido', {}), throwsA(isA<ApiError>()));
    // La visita sin venta sí se guarda (no vende)
    await motor.registrar('sin_venta', {'visita_id': 1});
    ahora = DateTime.utc(2026, 11, 1);
    expect(motor.relojAtrasado, isTrue);
    expect(motor.puedeVender, isFalse);
  });

  test('comandos del supervisor: bloquear, desbloquear y borrar', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    odoo.comandos = [{'id': 1, 'tipo': 'bloquear'}];
    odoo.estado = 'bloqueado';
    await motor.sincronizar();
    expect(motor.bloqueado, isTrue);
    expect(motor.puedeVender, isFalse);
    odoo.comandos = [{'id': 2, 'tipo': 'desbloquear'}];
    odoo.estado = 'activo';
    await motor.sincronizar();
    expect(odoo.ultimoLatido!['comandos_hechos'], [1]);
    expect(motor.bloqueado, isFalse);
    // Borrar: antes sube lo pendiente
    odoo.conSenal = false;
    final uuid = await motor.registrar('pedido', {'visita_id': 1});
    odoo.conSenal = true;
    odoo.comandos = [{'id': 3, 'tipo': 'borrar'}];
    await motor.sincronizar();
    expect(odoo.recibidas.keys, contains(uuid));
    expect(motor.emparejado, isFalse);
    expect(almacen.datos.containsKey(Claves.token), isFalse);
    expect(almacen.datos.containsKey(Claves.idInstalacion), isTrue);
  });

  test('token revocado: avisa y no vende', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    motor.api!.token = 'otro';
    await motor.sincronizar();
    expect(motor.noAutorizado, isTrue);
    expect(motor.puedeVender, isFalse);
  });

  test('fotos de productos: bajan una vez y se vuelven a pedir solo si cambian', () async {
    odoo.versionImagen = 'v1';
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(await motor.imagen(1), [1, 2, 3]);
    expect(await motor.imagen(2), isNull);
    expect(odoo.llamadas.where((l) => l == 'imagenes'), hasLength(1));
    await motor.sincronizar();
    expect(odoo.llamadas.where((l) => l == 'imagenes'), hasLength(1), reason: 'misma versión: no se pide de nuevo');
    odoo
      ..versionImagen = 'v2'
      ..catalogoMarca = 'm2';
    await motor.sincronizar();
    expect(odoo.llamadas.where((l) => l == 'imagenes'), hasLength(2));
  });

  test('PIN temporal: obliga a poner uno propio, que se cifra en el celular', () async {
    final motor = nuevoMotor();
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(await motor.solicitarPin(), 'Aviso enviado');
    expect(await motor.desbloquear('4821'), isTrue);
    expect(() => motor.cambiarPin('12'), throwsA(isA<ApiError>()));
    expect(() => motor.cambiarPin('9137'), throwsA(isA<ApiError>()), reason: 'El PIN propio es de 6 números');
    expect(() => motor.cambiarPin('123456'), throwsA(isA<ApiError>()), reason: 'Muy fácil');
    await motor.cambiarPin('491378');
    expect(motor.pinTemporal, isFalse);
    motor.bloquearPantalla();
    expect(await motor.desbloquear('4821'), isFalse);
    expect(await motor.desbloquear('491378'), isTrue);
    odoo.conSenal = false;
    await expectLater(motor.cambiarPin('246813'), throwsA(isA<ApiError>()));
  });

  test('zona horaria del celular al emparejar y en cada latido', () async {
    final plataforma = PlataformaFalsa();
    final motor = Motor(
      almacen: almacen,
      abrirBase: (_) async => BaseLocal(await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false))),
      crearApi: (url, db, token) => Api(url: url, db: db, token: token, cliente: odoo.cliente),
      reloj: () => ahora,
      plataforma: plataforma,
    );
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect((odoo.emparejarCuerpo!['dispositivo'] as Map)['zona'], 'America/Tijuana');
    expect(odoo.ultimoLatido!['zona'], 'America/Tijuana');
    expect(odoo.ultimoLatido!['bateria'], 0.42);
    // Lo capturado sin señal lleva desde cuándo no hay comunicación.
    final uuid = await motor.registrar('cobro', {'visita_id': 1, 'monto': 5, 'sin_senal': true});
    expect((await motor.cola!.buscar(uuid))!.datos['sin_senal_desde'], isA<String>());
    final otraOp = await motor.registrar('cobro', {'visita_id': 1, 'monto': 5, 'sin_senal': false});
    expect((await motor.cola!.buscar(otraOp))!.datos.containsKey('sin_senal_desde'), isFalse);
    // Sin plataforma (o sin zona) no se manda.
    final otro = nuevoMotor();
    await otro.iniciar();
    await otro.emparejar(qr);
    await otro.sincronizar();
    expect(odoo.ultimoLatido!.containsKey('zona'), isFalse);
  });

  test('posición en vivo: va en el latido cada posicion_cada_s, solo con el envío activo', () async {
    final motor = nuevoMotor()..ubicador = UbicadorQuieto(Posicion(32.5, -117.0, precision: 8, capturada: ahora));
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    expect(motor.posicionCada, 0);
    motor.seguimiento = true;
    motor.iniciarEnVivo(3);
    expect(motor.enVivo, isFalse, reason: 'Odoo no pidió posición (sin seguimiento)');
    odoo.posicionCada = 30;
    await motor.sincronizar();
    expect(motor.posicionCada, 30);
    expect(odoo.ultimoLatido!.containsKey('posicion'), isFalse, reason: 'Aún no está en vivo');
    motor.iniciarEnVivo(3);
    expect(motor.enVivo, isTrue);
    odoo.llamadas.clear();
    await motor.latidoEnVivo();
    expect((odoo.ultimoLatido!['posicion'] as Map)['lat'], 32.5);
    expect(odoo.llamadas, ['latido'], reason: 'Sin comandos ni pendientes: solo el latido, no baja nada');
    // Con algo por subir, el latido en vivo también lo sube.
    await motor.cola!.agregar('sin_venta', {'visita_id': 1, 'motivo_id': 1});
    odoo.llamadas.clear();
    await motor.latidoEnVivo();
    expect(odoo.llamadas, containsAll(['latido', 'subir']));
    // Odoo deja de pedirla: se detiene.
    odoo.posicionCada = 0;
    await motor.sincronizar();
    expect(motor.enVivo, isFalse);
    await motor.sincronizar();
    expect(odoo.ultimoLatido!.containsKey('posicion'), isFalse);
  });

  test('ticket: sale de Odoo al subir, se reimprime sin señal y el PDF pide señal', () async {
    final plataforma = PlataformaFalsa();
    final motor = Motor(
      almacen: almacen,
      abrirBase: (_) async => BaseLocal(await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
          options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false))),
      crearApi: (url, db, token) => Api(url: url, db: db, token: token, cliente: odoo.cliente),
      reloj: () => ahora,
      plataforma: plataforma,
    );
    await motor.iniciar();
    await motor.emparejar(qr);
    await motor.sincronizar();
    odoo.conSenal = false;
    final pedido = await motor.registrar('pedido', {'visita_id': 1, 'total': 100});
    final cobro = await motor.registrar('anticipo', {'visita_id': 1, 'monto': 100, 'pedido_uuid': pedido});
    await motor.registrar('sin_venta', {'visita_id': 2, 'motivo_id': 1});
    // Sin señal sale un ticket provisional armado en el celular.
    final provisional = await motor.ticket(pedido);
    expect(provisional.provisional, isTrue);
    expect(provisional.texto, contains(contains('TICKET PROVISIONAL')));
    await expectLater(motor.ticket(pedido, pdf: true), throwsA(isA<ApiError>()));
    final lista = await motor.operacionesConTicket();
    expect(lista.map((o) => o.uuid), [cobro, pedido], reason: 'Solo pedidos, cobros y devoluciones; el último arriba');
    expect(await motor.operacionesConTicket(visitaId: 2), isEmpty);
    odoo.conSenal = true;
    final t = await motor.ticket(pedido);
    expect(odoo.ultimoTicket, {'tipo': 'pedido', 'id': 1, 'pdf': false});
    expect(t.texto.first, 'ODAI');
    expect(t.ancho, 32);
    await motor.ticket(cobro);
    expect(odoo.ultimoTicket!['tipo'], 'cobro', reason: 'El cobro al vender sale como ticket de cobro');
    // Imprimir: primero hay que elegir la impresora.
    await expectLater(motor.imprimir(t), throwsA(isA<ApiError>()));
    await motor.elegirImpresora(const Impresora('PT-210', '00:11:22:33:44:55'));
    await motor.imprimir(t);
    expect(plataforma.impreso.keys.single, '00:11:22:33:44:55');
    expect(plataforma.impreso.values.single.sublist(0, 2), [0x1B, 0x40]);
    // Sin señal: se reimprime el que ya bajó; el PDF no.
    odoo.conSenal = false;
    expect((await motor.ticket(pedido)).texto, t.texto);
    await expectLater(motor.ticket(pedido, pdf: true), throwsA(isA<ApiError>()));
    odoo.conSenal = true;
    final conPdf = await motor.ticket(pedido, pdf: true);
    expect(conPdf.pdf, [37, 80, 68, 70]);
    expect(conPdf.nombre, 'PV-0001.pdf');
    // Preferencias del ticket.
    expect(await motor.preguntarTicket(), isTrue);
    await motor.elegirPreguntarTicket(false);
    expect(await motor.preguntarTicket(), isFalse);
    await motor.elegirTicketConAcentos(false);
    expect(await motor.ticketConAcentos(), isFalse);
  });
}

class UbicadorQuieto implements Ubicador {
  UbicadorQuieto(this.posicion);

  final Posicion posicion;

  @override
  Future<Posicion?> actual() async => posicion;
}

class PlataformaFalsa implements Plataforma {
  final impreso = <String, Uint8List>{};

  @override
  Future<String?> zona() async => 'America/Tijuana';

  @override
  Future<List<Impresora>> impresoras() async => const [Impresora('PT-210', '00:11:22:33:44:55')];

  @override
  Future<void> imprimir(String direccion, Uint8List bytes) async => impreso[direccion] = bytes;

  @override
  Future<void> compartirPdf(String nombre, Uint8List pdf, {bool whatsapp = true}) async {}

  @override
  Future<void> compartirTexto(String texto, {bool whatsapp = true}) async {}

  @override
  Future<double?> bateria() async => 0.42;

  bool segundoPlano = false;

  @override
  Future<bool> seguimientoEnSegundoPlano(bool prender) async => segundoPlano = prender;
}
