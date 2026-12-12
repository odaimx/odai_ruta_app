import 'package:flutter_test/flutter_test.dart';
import 'package:odai_ruta/src/almacen.dart';
import 'package:odai_ruta/src/base_local.dart';
import 'package:odai_ruta/src/motor.dart';
import 'package:odai_ruta/src/ruta.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  sqfliteFfiInit();

  late Motor motor;

  setUp(() async {
    final almacen = AlmacenEnMemoria();
    final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false));
    final base = BaseLocal(db);
    motor = Motor(almacen: almacen, abrirBase: (_) async => base);
    motor.base = base;
    motor.cola = Cola(base);
    await base.escribirVarios({
      'jornadas': [
        {
          'jornada': {'id': 3, 'ruta': 'Ruta Norte', 'state': 'abierta'},
          'config': {'moneda': {'symbol': r'$', 'position': 'before', 'decimals': 2}},
          'visitas': [
            {'id': 10, 'cliente': 'Lupita', 'estado': 'pendiente', 'secuencia': 2},
            {'id': 11, 'cliente': 'Contado', 'estado': 'sin_venta', 'secuencia': 1},
            {'id': 12, 'cliente': 'Tercero', 'estado': 'pendiente', 'secuencia': 3},
          ],
        }
      ],
      'catalogo': [
        {'id': 1, 'name': 'Refresco', 'precio': 20.0, 'uom_id': 1, 'uom': 'Pieza', 'barcodes': {'750': 1, '751': 9},
         'uoms': [{'id': 9, 'name': 'Caja de 12', 'factor': 12, 'precio': 240.0}]},
        {'id': 2, 'name': 'Combo', 'precio': 50.0, 'combo': [{'id': 1}]},
      ],
      'listas': {'5': {'1': 18.0, '1:9': 200.0}},
      'visita_lista': {'10': '5', '12': '0'},
      'iva': {'1': 1.16},
      'facturas': {
        '10': [
          {'id': 100, 'name': 'F1', 'saldo': 300.0},
          {'id': 101, 'name': 'F2', 'saldo': 200.0},
        ]
      },
    });
  });

  test('precios por lista y embalaje, con IVA', () async {
    final ruta = await Ruta.cargar(motor);
    final refresco = ruta.catalogo.first;
    expect(ruta.catalogo, hasLength(1), reason: 'Los combos aún no se venden desde la app');
    expect(ruta.precio(10, refresco), 18.0);
    expect(ruta.precio(10, refresco, uomId: 9), 200.0);
    expect(ruta.precio(12, refresco), 20.0, reason: 'Sin lista: precio de venta');
    expect(ruta.precio(12, refresco, uomId: 9), 240.0);
    final lineas = [Linea(producto: refresco, cantidad: 2), Linea(producto: refresco, cantidad: 1, uomId: 9)];
    expect(ruta.subtotal(10, lineas), 236.0);
    expect(ruta.total(10, lineas), closeTo(273.76, 0.001));
    final porCodigo = ruta.porCodigo('751')!;
    expect(porCodigo.$2, 9);
    expect(ruta.porCodigo('750')!.$2, isNull);
    expect(ruta.buscar('refres'), hasLength(1));
    expect(const Moneda()(1234.5), r'$1,234.50');
  });

  test('lo que espera en la cola ya se ve: visita con pedido y facturas abonadas', () async {
    await motor.cola!.agregar('pedido', {'visita_id': 10, 'total': 100.0});
    await motor.cola!.agregar('cobro', {'visita_id': 10, 'monto': 350.0, 'factura_ids': []});
    final ruta = await Ruta.cargar(motor);
    final visitas = ruta.visitas(3);
    expect(visitas.map((v) => v['id']), [12, 11, 10], reason: 'Pendientes primero; la 10 ya tiene pedido en la cola');
    expect(ruta.estado(visitas[2]), 'pedido');
    expect(ruta.pedidoEnCola(10), 100.0);
    final facturas = ruta.facturas(10);
    expect(facturas.map((f) => f['id']), [101]);
    expect(ruta.porCobrar(10), 150.0);
    final tablero = ruta.tablero(3);
    expect(tablero.vendido, 100.0);
    expect(tablero.cobrado, 350.0);
    expect([tablero.visitas, tablero.hechas, tablero.conPedido, tablero.sinVenta, tablero.pendientes], [3, 2, 1, 1, 1]);
  });

  test('cliente nuevo y cambios de contacto sin señal', () async {
    final uuidAlta = await motor.cola!.agregar('cliente_nuevo', {'jornada_id': 3, 'nombre': 'Doña Mary', 'telefono': '5512345678'});
    await motor.cola!.agregar('cliente', {'visita_id': 10, 'contacto': {'telefono': '5599990000', 'calle': 'Juárez 4'}});
    var ruta = await Ruta.cargar(motor);
    final provisional = Ruta.idProvisional(uuidAlta);
    expect(provisional, isNegative);
    final visitas = ruta.visitas(3);
    final nueva = visitas.firstWhere((v) => v['id'] == provisional);
    expect(nueva['cliente'], 'Doña Mary');
    expect(nueva['alta_ruta'], isTrue);
    expect(nueva['credito'], isA<Map>().having((c) => c['a_credito'], 'a_credito', isFalse),
        reason: 'El cliente nuevo nace de contado');
    final lupita = ruta.visita(3, 10)!;
    expect((lupita['contacto'] as Map)['telefono'], '5599990000', reason: 'El cambio se ve antes de subirlo');

    // Lo que se captura para el cliente nuevo se liga a su alta, no a un id que Odoo no conoce.
    await motor.registrar('cliente', {'visita_id': provisional, 'contacto': {'correo': 'mary@ejemplo.mx'}});
    final ops = await motor.cola!.pendientes(limite: 100);
    final cambio = ops.lastWhere((o) => o.tipo == 'cliente');
    expect(cambio.datos['visita_uuid'], uuidAlta);
    expect(cambio.datos.containsKey('visita_id'), isFalse);
    ruta = await Ruta.cargar(motor);
    expect(ruta.enCola(ruta.visita(3, provisional)!), isTrue);
  });

  test('cliente nuevo ya enviado: su id provisional lleva a la visita real (Ver ficha no se queda cargando)', () async {
    final uuidAlta = await motor.cola!.agregar('cliente_nuevo', {'jornada_id': 3, 'nombre': 'Doña Mary'});
    final provisional = Ruta.idProvisional(uuidAlta);
    await motor.cola!.aplicarResultados([
      {
        'uuid': uuidAlta,
        'estado': 'hecho',
        'resultado': {
          'visita_id': 50,
          'visita': {'id': 50, 'cliente': 'Doña Mary', 'estado': 'pendiente', 'secuencia': 9},
        },
      },
    ]);
    var ruta = await Ruta.cargar(motor);
    expect(ruta.idReal(provisional), 50);
    expect(ruta.visita(3, provisional)?['id'], 50, reason: 'Aunque la visita aún no baje, con lo que respondió Odoo');
    expect(ruta.visitas(3).where((v) => v['cliente'] == 'Doña Mary'), hasLength(1));
    // Lo que se capture con el id provisional sube con la visita real.
    await motor.registrar('cliente', {'visita_id': provisional, 'contacto': {'correo': 'mary@ejemplo.mx'}});
    final cambio = (await motor.cola!.pendientes(limite: 100)).lastWhere((o) => o.tipo == 'cliente');
    expect(cambio.datos['visita_id'], 50);
    // Cuando ya bajó la visita de Odoo, no se repite.
    final jornadas = (await motor.base!.leer('jornadas')) as List;
    ((jornadas.first as Map)['visitas'] as List).add({'id': 50, 'cliente': 'Doña Mary', 'estado': 'pendiente'});
    await motor.base!.escribir('jornadas', jornadas);
    ruta = await Ruta.cargar(motor);
    expect(ruta.visitas(3).where((v) => v['id'] == 50), hasLength(1));
  });

  test('para pedir factura: faltan datos fiscales hasta que se completan en el celular', () async {
    await motor.base!.escribirVarios({
      'jornadas': [
        {
          'jornada': {'id': 3, 'ruta': 'Ruta Norte', 'state': 'abierta'},
          'config': {
            'catalogos_fiscales': {
              'regimen': [{'id': 1, 'name': '612-Personas Físicas'}],
              'uso': [{'id': 2, 'name': 'G03-Gastos en general'}],
            },
          },
          'visitas': [
            {'id': 10, 'cliente': 'Lupita', 'estado': 'pendiente', 'fiscal': {'rfc': 'XAXX010101000', 'cp': ''}},
          ],
        }
      ],
    });
    var ruta = await Ruta.cargar(motor);
    expect(ruta.faltanFiscales(3, ruta.visita(3, 10)!), ['RFC', 'código postal', 'régimen fiscal', 'uso del CFDI']);
    await motor.cola!.agregar('cliente', {
      'visita_id': 10,
      'contacto': {'cp': '44100'},
      'fiscal': {'rfc': 'LUPA800101AB1', 'cp': '44100', 'regimen': 1, 'uso': 2},
    });
    ruta = await Ruta.cargar(motor);
    expect(ruta.faltanFiscales(3, ruta.visita(3, 10)!), isEmpty);
  });

  test('frase al azar para la pantalla del PIN, Anónimo sin autor', () async {
    expect(await motor.fraseAlAzar(), isNull);
    await motor.base!.escribirVarios({
      'frases': [
        {'texto': 'Querer es poder.', 'autor': ''},
      ],
    });
    final f = await motor.fraseAlAzar();
    expect(f?.texto, 'Querer es poder.');
    expect(f?.autor, 'Anónimo');
  });

  test('existencia del almacén de la ruta, descontando lo vendido sin subir', () async {
    await motor.base!.escribir('existencias', {
      '3': {'1': 30, '7': 4},
    });
    var ruta = await Ruta.cargar(motor);
    final refresco = ruta.catalogo.first;
    expect(ruta.existencia(3, refresco), 30.0);
    expect(ruta.existencia(4, refresco), isNull, reason: 'Otra jornada sin dato');
    expect(ruta.existencia(3, {'id': 99}), isNull, reason: 'Servicio: no se lleva existencia');
    // Un pedido de la jornada que aún no sube: 2 piezas y una caja de 12.
    await motor.cola!.agregar('pedido', {
      'visita_id': 10,
      'lineas': [
        {'product_id': 1, 'cantidad': 2},
        {'product_id': 1, 'cantidad': 1, 'uom_id': 9},
      ],
    });
    // Un pedido de una visita de otra jornada no cuenta.
    await motor.cola!.agregar('pedido', {
      'visita_id': 999,
      'lineas': [
        {'product_id': 1, 'cantidad': 5},
      ],
    });
    ruta = await Ruta.cargar(motor);
    expect(ruta.existencia(3, refresco), 16.0);
  });
}
