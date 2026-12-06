import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:odai_ruta/src/almacen.dart';
import 'package:odai_ruta/src/base_local.dart';
import 'package:odai_ruta/src/motor.dart';
import 'package:odai_ruta/src/pantallas/pin.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _frases = [
  {'texto': 'Todo lo puedo en Cristo que me fortalece.', 'autor': 'Filipenses 4:13', 'tipo': 'cita'},
  {'texto': 'Jehová es mi pastor; nada me faltará.', 'autor': 'Salmos 23:1', 'tipo': 'cita'},
  {'texto': 'Querer es poder.', 'autor': 'Anónimo', 'tipo': 'proverbio'},
  {'texto': 'Hoy es un buen día para vender.', 'autor': 'Anónimo', 'tipo': 'frase'},
];

Future<Motor> _motor() async {
  final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
      options: OpenDatabaseOptions(version: 1, onCreate: BaseLocal.crearTablas, singleInstance: false));
  final base = BaseLocal(db);
  final motor = Motor(almacen: AlmacenEnMemoria(), abrirBase: (_) async => base);
  motor.base = base;
  motor.cola = Cola(base);
  await base.escribirVarios({'frases': _frases});
  return motor;
}

void main() {
  sqfliteFfiInit();

  test('filtra por el tipo elegido y nunca repite la última', () async {
    final motor = await _motor();
    expect(await motor.tipoFrase(), 'todas');
    await motor.elegirTipoFrase('cita');
    final vistas = <String>[];
    for (var i = 0; i < 6; i++) {
      final f = (await motor.fraseAlAzar(math.Random(i)))!;
      expect(f.tipo, 'Cita bíblica');
      if (vistas.isNotEmpty) expect(f.texto, isNot(vistas.last), reason: 'Cada entrada trae una nueva');
      vistas.add(f.texto);
    }
    await motor.elegirTipoFrase('proverbio');
    expect((await motor.fraseAlAzar())!.texto, 'Querer es poder.');
    expect((await motor.fraseAlAzar())!.texto, 'Querer es poder.', reason: 'Si solo hay una, sí se repite');
    await motor.elegirTipoFrase('raro');
    expect(await motor.tipoFrase(), 'todas');
  });

  test('lo que bajó sin tipo (Odoo anterior) cuenta como frase', () async {
    final motor = await _motor();
    await motor.base!.escribirVarios({
      'frases': [
        {'texto': 'Sin tipo.', 'autor': ''},
      ],
    });
    await motor.elegirTipoFrase('frase');
    final f = (await motor.fraseAlAzar())!;
    expect((f.texto, f.autor, f.tipo), ('Sin tipo.', 'Anónimo', 'Frase'));
  });

  testWidgets('el PIN muestra la flecha a la altura del autor y el tipo elegido en el inicio', (tester) async {
    late Motor motor;
    await tester.runAsync(() async {
      motor = await _motor();
      await motor.elegirTipoFrase('cita');
    });
    tester.view.physicalSize = const Size(720, 1520);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: PantallaPin(motor: motor)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('frase')), findsOneWidget);
    expect(find.byKey(const ValueKey('frase_tipo')), findsNothing, reason: 'Qué ver se elige en el menú del inicio');
    expect(tester.widget<Text>(find.byKey(const ValueKey('frase_tipo_texto'))).data, 'Citas bíblicas');
    final autor = tester.widget<Text>(find.byKey(const ValueKey('frase_autor'))).data;
    expect(['Filipenses 4:13', 'Salmos 23:1'], contains(autor));
    final flecha = tester.getTopLeft(find.byKey(const ValueKey('frase_siguiente'))).dy;
    final textoAutor = tester.getTopLeft(find.byKey(const ValueKey('frase_autor'))).dy;
    expect((flecha - textoAutor).abs(), lessThan(4), reason: 'La flecha va a la altura del autor');
    await tester.tap(find.byKey(const ValueKey('frase_siguiente')));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull, reason: 'Sin desbordes en un celular de 720x1520');
  });
}
