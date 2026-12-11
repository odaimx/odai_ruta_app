import 'package:flutter_test/flutter_test.dart';
import 'package:odai_ruta/src/ticket.dart';
import 'package:odai_ruta/src/ticket_local.dart';

void main() {
  test('ESC/POS: inicia, PC850, un renglón por línea, avanza y corta', () {
    final b = escPos(['Hola', 'Total \$10.00']);
    expect(b.sublist(0, 5), [0x1B, 0x40, 0x1B, 0x74, 0x02]);
    expect(String.fromCharCodes(b.sublist(5, 10)), 'Hola\n');
    expect(b.sublist(b.length - 7), [0x1B, 0x64, 0x04, 0x1D, 0x56, 0x42, 0x00]);
  });

  test('acentos y ñ en PC850, o sin acento si la impresora no los muestra', () {
    final con = escPos(['Añadió ¿Sí?'], acentos: true);
    expect(con.sublist(5, 5 + 11), [0x41, 0xA4, 0x61, 0x64, 0x69, 0xA2, 0x20, 0xA8, 0x53, 0xA1, 0x3F]);
    final sin = escPos(['Añadió ¿Sí?'], acentos: false);
    expect(String.fromCharCodes(sin.sublist(5, 5 + 11)), 'Anadio ?Si?');
    // Lo que no existe en la impresora sale como "?" y nunca rompe el ticket.
    expect(String.fromCharCodes(escPos(['日'], acentos: true).sublist(5, 6)), '?');
  });

  test('renglones más largos que el papel se recortan al ancho', () {
    final b = escPos(['x' * 40], ancho: 32);
    expect(b.sublist(5).indexOf(0x0A), 32);
  });

  test('ticket e impresora desde el JSON de Odoo', () {
    final t = Ticket.desdeJson({'nombre': 'PV-1.pdf', 'texto': ['a', 'b'], 'ancho': 48, 'papel_mm': 80});
    expect([t.nombre, t.texto, t.ancho, t.papelMm, t.pdf], ['PV-1.pdf', ['a', 'b'], 48, 80, null]);
    expect(Ticket.desdeJson(t.paraGuardar()).texto, ['a', 'b']);
    expect(Impresora.desdeJson({'nombre': 'PT-210', 'direccion': 'AA:BB'})!.direccion, 'AA:BB');
    expect(Impresora.desdeJson({'nombre': 'x'}), isNull);
    expect(tiposConTicket['anticipo'], 'cobro');
  });

  test('centrar en columnas para las firmas', () {
    expect(centroEn('Recibió', 15), '    Recibió    ');
    expect(centroEn('x' * 20, 5), 'xxxxx');
  });
}
