import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:odai_ruta/src/almacen.dart';
import 'package:odai_ruta/src/base_local.dart';
import 'package:odai_ruta/src/motor.dart';
import 'package:odai_ruta/src/pantallas/inicio.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Motor> _motor({required List<Map> rutas}) async {
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false));
  final base = BaseLocal(db);
  final motor = Motor(almacen: AlmacenEnMemoria(), abrirBase: (_) async => base);
  motor.base = base;
  motor.cola = Cola(base);
  await base.escribirVarios({
    'jornadas': [
      {
        'jornada': {'id': 3, 'ruta': 'Norte Lunes', 'state': 'abierta', 'fecha': '2026-11-30'},
        'config': {'moneda': {'symbol': r'$', 'position': 'before', 'decimals': 2}},
        'visitas': [
          {'id': 10, 'cliente': 'Lupita', 'estado': 'pendiente', 'secuencia': 1},
        ],
      }
    ],
    'rutas': rutas,
  });
  return motor;
}

void main() {
  sqfliteFfiInit();

  test('la bajada guarda las rutas del vendedor', () {
    expect(partesBajada, contains('rutas'));
  });

  test('salir con otra ruta sin señal queda en la cola y lo dice', () async {
    final motor = await _motor(rutas: const []);
    final mensaje = await motor.salirConRuta(7);
    expect(mensaje, contains('Sin señal'));
    final pendientes = await motor.cola!.pendientes();
    expect(pendientes.single.tipo, 'abrir');
    expect(pendientes.single.datos, {'ruta_id': 7});
  });

  testWidgets('con varias rutas, el inicio ofrece salir con otra y las lista', (tester) async {
    late Motor motor;
    await tester.runAsync(() async {
      motor = await _motor(rutas: const [
        {'id': 1, 'name': 'Norte Lunes', 'dias': 'Lun'},
        {'id': 2, 'name': 'Norte Miércoles', 'dias': 'Mié'},
        {'id': 3, 'name': 'Norte Viernes', 'dias': ''},
      ]);
    });
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PantallaInicio(motor: motor)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('otra_ruta')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('otra_ruta')));
    await tester.pumpAndSettle();
    expect(find.text('¿Con qué ruta sale hoy?'), findsOneWidget);
    expect(find.byKey(const ValueKey('ruta_2')), findsOneWidget);
    expect(find.byKey(const ValueKey('ruta_3')), findsOneWidget);
  });

  testWidgets('con una sola ruta no aparece', (tester) async {
    late Motor motor;
    await tester.runAsync(() async {
      motor = await _motor(rutas: const [{'id': 1, 'name': 'Norte Lunes', 'dias': ''}]);
    });
    tester.view.physicalSize = const Size(900, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PantallaInicio(motor: motor)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('otra_ruta')), findsNothing);
  });
}
