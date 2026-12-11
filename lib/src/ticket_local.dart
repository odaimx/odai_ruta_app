import 'base_local.dart';
import 'ruta.dart';
import 'ticket.dart';

double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0.0;

/// Ticket provisional armado en el celular con lo que se capturó, para cuando no hay señal y Odoo aún no da folio.
/// Dice claramente que es provisional; el definitivo sale de Odoo en cuanto la operación suba.
Ticket ticketLocal(
  Operacion op,
  Ruta ruta, {
  required String empresa,
  required String vendedor,
  int ancho = 32,
}) {
  final r = <String>[];
  String centro(String t) {
    final c = t.length > ancho ? t.substring(0, ancho) : t;
    return '${' ' * ((ancho - c.length) ~/ 2)}$c';
  }

  String par(String izq, String der) {
    final espacio = ancho - der.length - 1;
    final i = izq.length > espacio ? izq.substring(0, espacio < 0 ? 0 : espacio) : izq;
    return '$i${' ' * (ancho - i.length - der.length).clamp(1, ancho)}$der';
  }

  void partir(String texto, {String sangria = ''}) {
    var resto = texto.trim();
    while (resto.isNotEmpty) {
      final cabe = ancho - sangria.length;
      if (resto.length <= cabe) {
        r.add('$sangria$resto');
        break;
      }
      var corte = resto.lastIndexOf(' ', cabe);
      if (corte <= 0) corte = cabe;
      r.add('$sangria${resto.substring(0, corte).trimRight()}');
      resto = resto.substring(corte).trimLeft();
    }
  }

  final linea = '-' * ancho;
  final visitaId = op.datos['visita_id'];
  int? jornadaId;
  Map? visita;
  for (final j in ruta.jornadas) {
    final id = (j['jornada'] as Map?)?['id'];
    if (id is! int || visitaId is! int) continue;
    final v = ruta.visita(id, visitaId);
    if (v != null) {
      jornadaId = id;
      visita = v;
      break;
    }
  }
  final moneda = jornadaId == null ? const Moneda() : ruta.moneda(jornadaId);
  final capturado = DateTime.tryParse('${op.capturado.replaceFirst(' ', 'T')}Z')?.toLocal();
  String dos(int n) => n.toString().padLeft(2, '0');
  final cuando = capturado == null
      ? op.capturado
      : '${dos(capturado.day)}/${dos(capturado.month)}/${capturado.year} ${dos(capturado.hour)}:${dos(capturado.minute)}';

  if (empresa.isNotEmpty) partir(empresa.length > ancho ? empresa : centro(empresa));
  r
    ..add(centro('TICKET PROVISIONAL'))
    ..add(centro('Pendiente de folio de Odoo'))
    ..add(linea)
    ..add(par(nombreTipoTicket[op.tipo] ?? op.tipo, cuando));
  final cliente = '${visita?['cliente'] ?? ''}'.trim();
  if (cliente.isNotEmpty) partir('Cliente: $cliente');
  if (vendedor.isNotEmpty) partir('Vendedor: $vendedor');
  r.add(linea);

  switch (op.tipo) {
    case 'pedido':
      final productos = {for (final p in ruta.catalogo) p['id']: p};
      for (final l in ((op.datos['lineas'] as List?) ?? const []).whereType<Map>()) {
        final producto = productos[l['product_id']];
        final cantidad = _num(l['cantidad']);
        final uomId = l['uom_id'] as int?;
        partir('${producto?['name'] ?? producto?['nombre'] ?? 'Producto ${l['product_id']}'}');
        if (producto != null && visitaId is int) {
          final precio = ruta.precio(visitaId, producto, uomId: uomId);
          final unidad = Linea(producto: producto, cantidad: cantidad, uomId: uomId).unidad;
          final cant = cantidad == cantidad.roundToDouble() ? cantidad.toStringAsFixed(0) : '$cantidad';
          r.add(par('  $cant ${unidad.isEmpty ? '' : '$unidad '}x ${moneda(precio)}', moneda(precio * cantidad)));
        } else {
          r.add('  Cantidad: $cantidad');
        }
      }
      r.add(linea);
      if (op.datos['subtotal'] is num) r.add(par('Subtotal', moneda(op.datos['subtotal'] as num)));
      r.add(par('TOTAL', moneda(_num(op.datos['total']))));
      r.add(op.datos['contado'] == true ? 'Contado' : 'Crédito');
    case 'cobro':
    case 'anticipo':
      r.add(par('Cobrado', moneda(_num(op.datos['monto']))));
      final diario = op.datos['journal_id'];
      final diarios = jornadaId == null ? const [] : ((ruta.config(jornadaId)['diarios'] as List?) ?? const []);
      for (final d in diarios.whereType<Map>()) {
        if (d['id'] == diario) partir('Forma de pago: ${d['name'] ?? d['nombre'] ?? ''}');
      }
      final referencia = '${op.datos['referencia'] ?? ''}'.trim();
      if (referencia.isNotEmpty) partir('Referencia: $referencia');
    case 'devolucion':
      final lineas = ((op.datos['lineas'] as List?) ?? const []).length;
      if (op.datos['todo'] == true) {
        r.add('Devolución de todo el pedido');
      } else {
        r.add('Productos devueltos: $lineas');
      }
      if (op.datos['monto'] is num) r.add(par('Importe', moneda(op.datos['monto'] as num)));
  }
  final mitad = (ancho - 2) ~/ 2;
  r
    ..add(linea)
    ..add('')
    ..add('')
    ..add('${'_' * mitad}  ${'_' * mitad}')
    ..add('${centroEn('Entregó', mitad)}  ${centroEn('Recibió', mitad)}')
    ..add('')
    ..add(centro('Clave: ${op.uuid.substring(0, 8).toUpperCase()}'));
  return Ticket(nombre: 'ticket-provisional.pdf', texto: r, ancho: ancho, papelMm: ancho >= 48 ? 80 : 58, provisional: true);
}

/// [texto] centrado en un espacio de [ancho] caracteres (rellena a la derecha para alinear columnas).
String centroEn(String texto, int ancho) {
  final t = texto.length > ancho ? texto.substring(0, ancho) : texto;
  final izq = (ancho - t.length) ~/ 2;
  return '${' ' * izq}$t${' ' * (ancho - t.length - izq)}';
}
