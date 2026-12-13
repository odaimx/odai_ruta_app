import 'package:flutter/material.dart';

import '../motor.dart';
import '../ruta.dart';
import '../tema.dart';
import 'cliente.dart';
import 'cliente_datos.dart';
import 'cobro.dart';
import 'comun.dart';
import 'sin_venta.dart';
import 'tickets.dart';

/// Levantar pedido: buscar o escanear productos, carrito, contado o crédito, factura. El precio lo pone la lista
/// de precios del cliente; el vendedor no lo cambia (si está mal, la oficina corrige la lista).
class PantallaPedido extends StatefulWidget {
  const PantallaPedido({super.key, required this.motor, required this.jornadaId, required this.visitaId});

  final Motor motor;
  final int jornadaId;
  final int visitaId;

  @override
  State<PantallaPedido> createState() => _PantallaPedidoState();
}

class _PantallaPedidoState extends State<PantallaPedido> {
  Ruta? _ruta;
  Map? _visita;

  /// La visita en Odoo (un cliente nuevo ya enviado deja su id provisional por el real).
  int get _vid => _ruta?.idReal(widget.visitaId) ?? widget.visitaId;
  final _lineas = <Linea>[];
  final _uomElegido = <int, int>{};

  /// Variante elegida de cada producto con atributos (por plantilla).
  final _variante = <int, int>{};
  String _busqueda = '';
  bool _contado = false;
  bool _factura = false;
  final _nota = TextEditingController();
  bool _enviando = false;

  @override
  void initState() {
    super.initState();
    Ruta.cargar(widget.motor).then((r) {
      final v = r.visita(widget.jornadaId, widget.visitaId);
      if (!mounted) return;
      setState(() {
        _ruta = r;
        _visita = v;
        _contado = ((v?['credito'] as Map?)?['a_credito']) != true;
        // Pide factura por costumbre, pero solo se marca sola si ya tiene sus datos fiscales.
        _factura = v?['pide_factura'] == true && v != null && r.faltanFiscales(widget.jornadaId, v).isEmpty;
      });
    });
  }

  /// Vuelve a leer la visita (después de cobrar o de modificar el cliente) sin perder el carrito.
  Future<void> _recargar() async {
    final r = await Ruta.cargar(widget.motor);
    if (!mounted) return;
    setState(() {
      _ruta = r;
      _visita = r.visita(widget.jornadaId, widget.visitaId) ?? _visita;
    });
  }

  Future<void> _ir(Widget pantalla) async {
    await Navigator.push(context, MaterialPageRoute(builder: (_) => pantalla));
    await _recargar();
  }

  Future<void> _sinVenta() async {
    if (_lineas.isNotEmpty &&
        !await confirmar(
          context,
          'Sin venta',
          'Ya agregó productos. ¿Descartarlos y registrar la visita sin venta?',
          si: 'Sin venta',
        )) {
      return;
    }
    if (!mounted) return;
    await _ir(PantallaSinVenta(motor: widget.motor, jornadaId: widget.jornadaId, visitaId: _vid));
    if (mounted && _ruta != null && _visita != null && _ruta!.estado(_visita!) == 'sin_venta') Navigator.pop(context);
  }

  Future<void> _modificarCliente() =>
      _ir(PantallaDatosCliente(motor: widget.motor, jornadaId: widget.jornadaId, visita: _visita));

  /// Para pedir factura el cliente necesita sus datos fiscales: si faltan, se ofrece completarlos ahí mismo.
  Future<bool> _puedeFacturar() async {
    final faltan = _ruta!.faltanFiscales(widget.jornadaId, _visita!);
    if (faltan.isEmpty) return true;
    final completar = await confirmar(
      context,
      'Faltan datos fiscales',
      'Para facturarle a su nombre falta: ${faltan.join(', ')}. Complételos en Modificar cliente con la '
          'Constancia de Situación Fiscal.',
      si: 'Completar',
    );
    if (!completar || !mounted) return false;
    await _modificarCliente();
    if (!mounted) return false;
    final siguen = _ruta!.faltanFiscales(widget.jornadaId, _visita!);
    if (siguen.isNotEmpty) avisar(context, 'Aún falta: ${siguen.join(', ')}.', error: true);
    return siguen.isEmpty;
  }

  @override
  void dispose() {
    _nota.dispose();
    super.dispose();
  }

  void _agregar(Map producto, {int? uomId, double cantidad = 1}) =>
      _poner(producto, uomId, _cantidad(producto, uomId) + cantidad);

  Future<void> _escanear() async {
    final codigo = await escanear(context, titulo: 'Escanear producto');
    if (codigo == null || !mounted) return;
    final hallado = _ruta!.porCodigo(codigo);
    if (hallado == null) {
      avisar(context, 'No hay un producto con el código $codigo.', error: true);
      return;
    }
    _agregar(hallado.$1, uomId: hallado.$2);
    avisar(context, 'Agregado: ${hallado.$1['name']}');
  }

  Future<void> _enviar() async {
    if (_factura && !await _puedeFacturar()) {
      if (mounted) avisar(context, 'Sin datos fiscales completos no se puede enviar con factura.', error: true);
      return;
    }
    if (!mounted) return;
    final ruta = _ruta!;
    final v = _visita!;
    final moneda = ruta.moneda(widget.jornadaId);
    final total = moneda.redondear(ruta.total(_vid, _lineas));
    final credito = (v['credito'] as Map?) ?? const {};
    final disponible = credito['disponible_ruta'];
    if (!_contado && disponible is num && total > disponible - ruta.pedidoEnCola(_vid)) {
      final seguir = await confirmar(
        context,
        'Crédito insuficiente',
        'El pedido (${moneda(total)}) pasa del crédito disponible. Odoo lo dejará retenido para que la oficina '
            'decida. ¿Enviarlo así? También puede cambiarlo a contado.',
        si: 'Enviar',
      );
      if (!seguir || !mounted) return;
    }
    setState(() => _enviando = true);
    try {
      final uuid = await widget.motor.registrar('pedido', {
        'visita_id': _vid,
        'lineas': _lineas.map((l) => l.paraOdoo()).toList(),
        'nota': _nota.text.trim(),
        'contado': _contado,
        'factura': _factura,
        'subtotal': moneda.redondear(ruta.subtotal(_vid, _lineas)),
        'total': total,
        'sin_senal': !widget.motor.conSenal,
      });
      if (!mounted) return;
      final config = ruta.config(widget.jornadaId);
      if (_contado && config['cobro_venta'] != null && config['cobro_venta'] != 'no') {
        await showDialog<void>(
          context: context,
          barrierDismissible: false,
          builder: (_) => _CobroAlVender(
            motor: widget.motor,
            visitaId: _vid,
            pedidoUuid: uuid,
            total: total,
            moneda: moneda,
            config: config,
          ),
        );
      }
      if (mounted) {
        avisar(context, 'Pedido por ${moneda(total)} guardado.');
        await ofrecerTicket(context, widget.motor, uuid);
      }
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) {
        setState(() => _enviando = false);
        avisar(context, textoError(e), error: true);
      }
    }
  }

  Linea? _linea(Map producto, int? uomId) {
    for (final l in _lineas) {
      if (l.productId == producto['id'] && l.uomId == uomId) return l;
    }
    return null;
  }

  double _cantidad(Map producto, int? uomId) => _linea(producto, uomId)?.cantidad ?? 0;

  /// Factor de la unidad (embalaje) contra la unidad del producto.
  static double _factor(Map producto, int? uomId) {
    if (uomId == null) return 1;
    final u = ((producto['uoms'] as List?) ?? const []).whereType<Map>().where((u) => u['id'] == uomId).firstOrNull;
    return (u?['factor'] as num?)?.toDouble() ?? 1;
  }

  /// Kits que se pueden armar con la existencia de sus componentes (null: no es kit o no se sabe).
  static int? _armables(Map producto) =>
      ((producto['kit'] as List?) ?? const []).isEmpty ? null : (producto['existencia'] as num?)?.floor();

  /// Lo que se muestra de un kit: cuántos se arman con lo que hay en el almacén de la ruta (ya descontado lo
  /// vendido sin subir). Null si no es kit o no se sabe.
  static int? _alcanza(Map producto, double? existencia) =>
      ((producto['kit'] as List?) ?? const []).isEmpty ? null : existencia?.floor() ?? _armables(producto);

  static String _textoExistencia(double existencia, Map producto) =>
      'Existencia: ${_textoCantidad(existencia)} ${producto['uom'] ?? ''}'.trim();

  /// Al tocar el producto: referencia, existencia (o cuántos kits alcanzan y sus componentes), descripción corta y
  /// notas internas. Todo viene en lo que se bajó: funciona sin señal.
  void _detalle(Ruta ruta, Map p) {
    final existencia = ruta.existencia(widget.jornadaId, p);
    final alcanza = _alcanza(p, existencia);
    final kit = ((p['kit'] as List?) ?? const []).whereType<Map>().toList();
    final codigo = '${p['code'] ?? ''}'.trim();
    final descripcion = '${p['descripcion'] ?? ''}'.trim();
    final nota = '${p['nota'] ?? ''}'.trim();
    final tema = Theme.of(context);
    const rojo = TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: rojoOdai);
    const normal = TextStyle(fontSize: 16, fontWeight: FontWeight.w600, color: Color(0xFF222222));
    Widget seccion(String titulo) => Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 4),
      child: Text(titulo, style: tema.textTheme.titleSmall?.copyWith(color: moradoOscuro, fontWeight: FontWeight.w700)),
    );
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
          child: SingleChildScrollView(
            key: ValueKey('detalle_${p['id']}'),
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${p['name']}', style: tema.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800)),
                if (codigo.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text('Referencia: $codigo', style: const TextStyle(fontSize: 16)),
                  ),
                const SizedBox(height: 8),
                if (alcanza != null)
                  Text(alcanza <= 0 ? 'Sin existencia para armarlo' : 'Alcanza para $alcanza',
                      style: alcanza <= 0 ? rojo : normal)
                else if (existencia != null)
                  Text(_textoExistencia(existencia, p), style: existencia <= 0 ? rojo : normal),
                if (kit.isNotEmpty) ...[
                  seccion('Componentes'),
                  for (final k in kit)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        '${_textoCantidad((k['cantidad'] as num?)?.toDouble() ?? 0)} ${k['uom'] ?? ''} · ${k['name']}',
                        style: const TextStyle(fontSize: 15),
                      ),
                    ),
                ],
                if (descripcion.isNotEmpty) ...[seccion('Descripción'), Text(descripcion, style: const TextStyle(fontSize: 15))],
                if (nota.isNotEmpty) ...[seccion('Notas internas'), Text(nota, style: const TextStyle(fontSize: 15))],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _poner(Map producto, int? uomId, double cantidad) {
    // El mismo número que se muestra: lo del almacén al día, menos lo vendido que aún no sube.
    final armables = _alcanza(producto, _ruta?.existencia(widget.jornadaId, producto));
    if (armables != null && cantidad > 0) {
      // Lo de este kit en otras unidades también cuenta.
      final otras = _lineas
          .where((l) => l.productId == producto['id'] && l.uomId != uomId)
          .fold(0.0, (s, l) => s + l.cantidad * _factor(producto, l.uomId));
      final pedidos = otras + cantidad * _factor(producto, uomId);
      if (armables <= 0) {
        avisar(context, 'No hay existencia para armar ${producto['name']}: falta un componente.', error: true);
        return;
      }
      if (pedidos > armables + 1e-9) {
        avisar(context, 'Solo hay existencia para $armables kits de ${producto['name']}.', error: true);
        final maximo = ((armables - otras) / _factor(producto, uomId)).floorToDouble();
        if (maximo <= 0) return;
        cantidad = maximo;
      }
    }
    setState(() {
      // La tarjeta se queda en la variante que se está moviendo. Antes, al llegar a 0 la tarjeta saltaba a otra
      // variante del mismo producto que ya iba en el pedido (con su cantidad) y el siguiente "−" la restaba a ella.
      final plantilla = producto['plantilla'];
      if (plantilla is int) _variante[plantilla] = producto['id'] as int;
      final l = _linea(producto, uomId);
      if (cantidad <= 0) {
        if (l != null) _lineas.remove(l);
      } else if (l != null) {
        l.cantidad = cantidad;
      } else {
        _lineas.add(Linea(producto: producto, cantidad: cantidad, uomId: uomId));
      }
    });
  }

  /// Teclear la cantidad (también decimales, para productos a granel).
  Future<void> _teclear(Map producto, int? uomId) async {
    final actual = _cantidad(producto, uomId);
    final control = TextEditingController(text: actual > 0 ? _textoCantidad(actual) : '');
    final r = await showDialog<double>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('${producto['name']}'),
        content: TextField(
          controller: control,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: const InputDecoration(labelText: 'Cantidad'),
          onSubmitted: (t) => Navigator.pop(c, double.tryParse(t.replaceAll(',', '.')) ?? 0),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancelar')),
          FilledButton(
            onPressed: () => Navigator.pop(c, double.tryParse(control.text.replaceAll(',', '.')) ?? 0),
            child: const Text('Listo'),
          ),
        ],
      ),
    );
    if (r != null) _poner(producto, uomId, r);
  }

  /// "1.0" como lo pide la oficina para los componentes del kit.
  static String _numero(Object? n) => n is num ? n.toDouble().toStringAsFixed(n == n.roundToDouble() ? 1 : 2) : '$n';

  static String _textoCantidad(double c) => c == c.roundToDouble() ? '${c.toInt()}' : '$c';

  /// Un producto con atributos en una sola tarjeta: arriba su nombre, luego un renglón por atributo (sabor,
  /// tamaño...) y al elegir la combinación, la variante con su precio, embalajes y cantidad.
  Widget _filaVariantes(Ruta ruta, Moneda moneda, List<Map> encontradas) {
    final todas = ruta.variantes(encontradas.first);
    final plantilla = encontradas.first['plantilla'] as int;
    // Si la búsqueda (o un código escaneado) dio solo algunas variantes, se elige entre esas.
    final candidatas = encontradas.length == todas.length ? todas : encontradas;
    final elegida =
        candidatas.where((v) => v['id'] == _variante[plantilla]).firstOrNull ??
        candidatas.where((v) => _lineas.any((l) => l.productId == v['id'])).firstOrNull ??
        candidatas.first;
    List<String> valores(Map v) => [for (final a in (v['atributos'] as List? ?? const [])) '${(a as List).last}'];
    final nombres = [for (final a in (elegida['atributos'] as List? ?? const [])) '${(a as List).first}'];
    final actuales = valores(elegida);

    void elegir(int i, String valor) {
      // La variante con ese valor que más se parece a la elegida (conserva lo demás si existe).
      Map? mejor;
      var puntos = -1;
      for (final v in todas) {
        final vs = valores(v);
        if (vs.length <= i || vs[i] != valor) continue;
        var p = 0;
        for (var j = 0; j < vs.length && j < actuales.length; j++) {
          if (j != i && vs[j] == actuales[j]) p++;
        }
        if (p > puntos) {
          puntos = p;
          mejor = v;
        }
      }
      if (mejor != null) setState(() => _variante[plantilla] = mejor!['id'] as int);
    }

    // Un desplegable por atributo (sabor, tamaño...): no llena la tarjeta de botones.
    // Uno por renglón, a todo lo ancho: en celulares angostos no se sale de la tarjeta.
    final selector = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        for (var i = 0; i < nombres.length; i++)
          _desplegable(
            nombres[i],
            [
              for (final valor in {
                for (final v in todas)
                  if (valores(v).length > i) valores(v)[i],
              })
                (
                  valor,
                  // Atenuado si no existe con lo demás que está elegido (al elegirlo cambia lo demás).
                  todas.any((v) {
                    final vs = valores(v);
                    if (vs.length <= i || vs[i] != valor) return false;
                    for (var j = 0; j < vs.length && j < actuales.length; j++) {
                      if (j != i && vs[j] != actuales[j]) return false;
                    }
                    return true;
                  }),
                ),
            ],
            actuales.length > i ? actuales[i] : null,
            key: ValueKey('atributo_${plantilla}_$i'),
            onChanged: (valor) => elegir(i, valor),
          ),
      ],
    );
    final otras = _lineas.where((l) => l.productId != elegida['id'] && todas.any((v) => v['id'] == l.productId));
    return _fila(
      ruta,
      moneda,
      elegida,
      titulo: '${elegida['plantilla_nombre'] ?? elegida['name']}',
      selector: selector,
      nota: otras.isEmpty
          ? null
          : 'En el pedido: ${otras.map((l) => '${_textoCantidad(l.cantidad)} ${valores(l.producto).join(' ')}').join(', ')}',
    );
  }

  Widget _desplegable(
    String atributo,
    List<(String, bool)> opciones,
    String? elegido, {
    required ValueChanged<String> onChanged,
    Key? key,
  }) => Container(
    key: key,
    // Alto fijo con el texto centrado: con isDense y relleno vertical, el texto se veía cortado por arriba y abajo.
    constraints: const BoxConstraints(minHeight: 44),
    alignment: Alignment.centerLeft,
    padding: const EdgeInsets.only(left: 10, right: 4),
    decoration: BoxDecoration(
      color: lavanda,
      borderRadius: BorderRadius.circular(6),
      border: Border.all(color: bordeMorado),
    ),
    child: DropdownButtonHideUnderline(
      child: DropdownButton<String>(
        value: opciones.any((o) => o.$1 == elegido) ? elegido : null,
        isExpanded: true,
        itemHeight: null,
        borderRadius: BorderRadius.circular(8),
        hint: Text(atributo),
        selectedItemBuilder: (_) => [
          for (final o in opciones)
            Align(
              alignment: Alignment.centerLeft,
              child: Text(
                '$atributo: ${o.$1}',
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: const TextStyle(fontSize: 14, height: 1.2, fontWeight: FontWeight.w700, color: Color(0xFF111111)),
              ),
            ),
        ],
        items: [
          for (final o in opciones)
            DropdownMenuItem(
              value: o.$1,
              child: Text(
                o.$1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 15, color: o.$2 ? const Color(0xFF111111) : const Color(0xFF9E9E9E)),
              ),
            ),
        ],
        onChanged: (v) {
          if (v != null) onChanged(v);
        },
      ),
    ),
  );

  Widget _fila(Ruta ruta, Moneda moneda, Map p, {String? titulo, Widget? selector, String? nota}) {
    final uoms = ((p['uoms'] as List?) ?? const []).whereType<Map>().toList();
    final uomId = _uomElegido[p['id']];
    final unidad = uomId == null ? '${p['uom']}' : '${uoms.firstWhere((u) => u['id'] == uomId)['name']}';
    final cantidad = _cantidad(p, uomId);
    final kit = ((p['kit'] as List?) ?? const []).whereType<Map>().toList();
    final existencia = ruta.existencia(widget.jornadaId, p);
    final alcanza = _alcanza(p, existencia);
    final enCarrito = _lineas.where((l) => l.productId == p['id']).fold(0.0, (s, l) => s + l.cantidad);
    final mostrarFoto =
        ruta.config(widget.jornadaId)['imagenes'] == true ||
        (p['imagen'] is String && (p['imagen'] as String).isNotEmpty);
    Widget unidadChip(String nombre, bool elegida, VoidCallback onTap) => InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Container(
        constraints: const BoxConstraints(minWidth: 96, minHeight: 36),
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: lavanda,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: elegida ? moradoOdai : bordeMorado, width: elegida ? 1.6 : 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (elegida) const Padding(padding: EdgeInsets.only(right: 4), child: Icon(Icons.check, size: 18)),
            // Un embalaje de nombre largo se corta en vez de salirse de la tarjeta.
            Flexible(
              child: Text(
                nombre,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: elegida ? FontWeight.w700 : FontWeight.w500,
                  color: const Color(0xFF111111),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return TarjetaOdai(
      key: ValueKey('producto_${p['id']}'),
      margen: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
      padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
      child: Row(
        children: [
          if (mostrarFoto)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              // Las variantes sin foto propia usan la del producto (se baja una sola vez).
              child: GestureDetector(
                onTap: () => _detalle(ruta, p),
                child: Miniatura(motor: widget.motor, productoId: (p['imagen_id'] as int?) ?? p['id'] as int, lado: 50),
              ),
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Al tocar el nombre se abre el detalle (referencia, existencia, componentes, notas).
                InkWell(
                  key: ValueKey('nombre_${p['id']}'),
                  onTap: () => _detalle(ruta, p),
                  child: Text(
                    (titulo ?? '${p['name']}').toUpperCase(),
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800, color: Color(0xFF222222)),
                  ),
                ),
                // El precio abajo del nombre; luego los atributos.
                Text(
                  '${moneda(ruta.precio(_vid, p, uomId: uomId))} / $unidad',
                  style: const TextStyle(fontSize: 16, color: Color(0xFF222222)),
                ),
                if (selector != null) Padding(padding: const EdgeInsets.only(top: 6), child: selector),
                if (kit.isNotEmpty)
                  Text(
                    'KIT: ${kit.map((k) => '${_numero(k['cantidad'])} ${k['name']}').join(', ')}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: const Color(0xFF333333)),
                  ),
                if (alcanza != null)
                  Text(
                    alcanza <= 0 ? 'Sin existencia para armarlo' : 'Alcanza para $alcanza',
                    key: ValueKey('armables_${p['id']}'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: alcanza <= 0 ? rojoOdai : const Color(0xFF333333),
                    ),
                  )
                else if (existencia != null)
                  Text(
                    _textoExistencia(existencia, p),
                    key: ValueKey('existencia_${p['id']}'),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: existencia <= 0 ? rojoOdai : const Color(0xFF333333),
                    ),
                  ),
                if (uoms.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        unidadChip('${p['uom']}', uomId == null, () => setState(() => _uomElegido.remove(p['id']))),
                        for (final u in uoms)
                          unidadChip(
                            '${u['name']}',
                            uomId == u['id'],
                            () => setState(() => _uomElegido[p['id'] as int] = u['id'] as int),
                          ),
                      ],
                    ),
                  ),
                if (enCarrito > 0 && cantidad == 0)
                  Text(
                    'En el pedido: ${_textoCantidad(enCarrito)} en otra unidad',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: moradoOscuro),
                  ),
                if (nota != null)
                  Text(nota, style: Theme.of(context).textTheme.bodySmall?.copyWith(color: moradoOscuro)),
              ],
            ),
          ),
          if (cantidad == 0)
            SizedBox(
              width: 50,
              height: 46,
              child: OutlinedButton(
                key: ValueKey('agregar_${p['id']}'),
                // Kit incompleto: no se puede vender.
                onPressed: alcanza != null && alcanza <= 0 ? null : () => _poner(p, uomId, 1),
                style: OutlinedButton.styleFrom(backgroundColor: lavanda, padding: EdgeInsets.zero),
                child: const Icon(Icons.add, size: 36, color: Color(0xFF111111)),
              ),
            )
          else
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline, color: moradoOscuro),
                  iconSize: 30,
                  onPressed: () => _poner(p, uomId, cantidad - 1),
                ),
                InkWell(
                  onTap: () => _teclear(p, uomId),
                  child: Container(
                    constraints: const BoxConstraints(minWidth: 44),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: lavanda,
                      border: Border.all(color: moradoOdai),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      _textoCantidad(cantidad),
                      textAlign: TextAlign.center,
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.add_circle_outline, color: moradoOscuro),
                  iconSize: 30,
                  onPressed: () => _poner(p, uomId, cantidad + 1),
                ),
              ],
            ),
        ],
      ),
    );
  }

  /// Revisar antes de enviar: renglones, contado o crédito, factura y nota.
  Future<void> _revisar() async {
    final ruta = _ruta!;
    final v = _visita!;
    final moneda = ruta.moneda(widget.jornadaId);
    final aCredito = ((v['credito'] as Map?)?['a_credito']) == true;
    final enviar = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => StatefulBuilder(
        builder: (c, refrescar) {
          void cambiar(VoidCallback f) {
            setState(f);
            refrescar(() {});
          }

          final total = ruta.total(_vid, _lineas);
          return Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(c).viewInsets.bottom),
            child: ConstrainedBox(
              constraints: BoxConstraints(maxHeight: MediaQuery.of(c).size.height * 0.85),
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                children: [
                  Text('Pedido de ${v['cliente']}', style: Theme.of(c).textTheme.titleLarge),
                  for (final l in List.of(_lineas))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text('${l.producto['name']}'),
                      subtitle: Text(
                        '${_textoCantidad(l.cantidad)} ${l.unidad} × '
                        '${moneda(ruta.precio(_vid, l.producto, uomId: l.uomId))}',
                      ),
                      trailing: IconButton(
                        tooltip: 'Quitar',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => cambiar(() => _lineas.remove(l)),
                      ),
                    ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('De contado'),
                    subtitle: Text(
                      [
                        if (!aCredito) 'Este cliente no tiene crédito',
                        if (_contado && ruta.config(widget.jornadaId)['tipo_ruta'] == 'preventa')
                          'Preventa: lo cobra el chofer al entregar',
                      ].join('. '),
                    ),
                    value: _contado,
                    onChanged: aCredito ? (x) => cambiar(() => _contado = x) : null,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Quiere factura'),
                    value: _factura,
                    subtitle: ruta.faltanFiscales(widget.jornadaId, _visita!).isEmpty
                        ? null
                        : Text(
                            'Faltan: ${ruta.faltanFiscales(widget.jornadaId, _visita!).join(', ')}',
                            style: TextStyle(color: Theme.of(c).colorScheme.error),
                          ),
                    onChanged: (x) async {
                      if (x && !await _puedeFacturar()) return;
                      cambiar(() => _factura = x);
                    },
                  ),
                  TextField(
                    controller: _nota,
                    decoration: const InputDecoration(labelText: 'Nota'),
                    maxLines: 2,
                  ),
                  const SizedBox(height: 12),
                  FilledButton.icon(
                    key: const ValueKey('enviar_pedido'),
                    onPressed: _lineas.isEmpty ? null : () => Navigator.pop(c, true),
                    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(62)),
                    icon: const Icon(Icons.send, size: 28),
                    label: Text(
                      'Enviar ${moneda(total)}',
                      style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
    if (enviar == true) await _enviar();
  }

  @override
  Widget build(BuildContext context) {
    final ruta = _ruta;
    final visita = _visita;
    if (ruta == null) {
      return Scaffold(
        appBar: AppBar(),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    // Reparto no vende; a un cliente con bloqueo total no se le vende (solo se le cobra).
    final noVende = visita == null
        ? 'No se encontró el cliente en el celular. Toque Actualizar en la lista de clientes.'
        : ruta.esReparto(widget.jornadaId)
        ? 'Esta ruta es de reparto: aquí no se levantan pedidos.'
        : ruta.bloqueoTotal(visita)
        ? 'A este cliente no se le vende en ruta, solo se le cobra.'
              '${ruta.motivoBloqueo(visita).isEmpty ? '' : '\nMotivo: ${ruta.motivoBloqueo(visita)}'}'
        : null;
    if (noVende != null || visita == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(noVende ?? '', key: const ValueKey('no_vende'), textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 17)),
          ),
        ),
      );
    }
    final v = visita;
    final moneda = ruta.moneda(widget.jornadaId);
    final resultados = ruta.buscar(_busqueda);
    // Una tarjeta por producto: las variantes encontradas de un mismo producto van juntas.
    final tarjetas = <List<Map>>[];
    final porPlantilla = <int, List<Map>>{};
    for (final p in resultados) {
      if (ruta.variantes(p).isEmpty) {
        tarjetas.add([p]);
      } else {
        porPlantilla
            .putIfAbsent(p['plantilla'] as int, () {
              final grupo = <Map>[];
              tarjetas.add(grupo);
              return grupo;
            })
            .add(p);
      }
    }
    final total = ruta.total(_vid, _lineas);
    final piezas = _lineas.length;
    final credito = (v['credito'] as Map?) ?? const {};
    final disponible = credito['disponible_ruta'];
    // Sin el módulo de crédito en Odoo no hay "Disponible" que mostrar.
    final conCredito = credito['activo'] != false;
    final textoDisponible = credito['a_credito'] == true
        ? (disponible is num ? moneda(disponible - ruta.pedidoEnCola(_vid)) : 'Sin límite')
        : 'Contado';
    final abierta = (ruta.jornada(widget.jornadaId)?['jornada'] as Map?)?['state'] == 'abierta';
    const chico = TextStyle(fontSize: 15, color: Color(0xFF111111));
    return Scaffold(
      appBar: CabeceraOdai(
        titulo: widget.motor.nombreVendedor.isEmpty ? '${v['cliente']}' : widget.motor.nombreVendedor,
        subtitulo: '${(v['comercial'] as String?)?.isNotEmpty == true ? v['comercial'] : v['cliente']}',
      ),
      body: Column(
        children: [
          BarraAcciones(
            motor: widget.motor,
            acciones: [
              Accion(
                Icons.person,
                'Ver ficha',
                () => _ir(PantallaCliente(motor: widget.motor, jornadaId: widget.jornadaId, visitaId: _vid)),
                principal: true,
              ),
              if (abierta && ruta.cobra(widget.jornadaId))
                Accion(
                  Icons.payments,
                  'Cobrar',
                  () => _ir(PantallaCobro(motor: widget.motor, jornadaId: widget.jornadaId, visitaId: _vid)),
                ),
              if (abierta && ruta.estado(v) == 'pendiente') Accion(Icons.block, 'Sin venta', _sinVenta),
              Accion(Icons.edit, 'Modificar cliente', _modificarCliente),
            ],
            centro: Table(
              key: const ValueKey('saldos'),
              defaultColumnWidth: const IntrinsicColumnWidth(),
              children: [
                if (conCredito || credito['a_credito'] != true)
                  TableRow(
                    children: [
                      Text(conCredito ? 'Disponible:  ' : 'Venta:  ', style: chico),
                      Text(textoDisponible, style: chico, textAlign: TextAlign.right),
                    ],
                  ),
                TableRow(
                  children: [
                    const Text('Por cobrar:  ', style: chico),
                    Text(moneda(ruta.porCobrar(_vid)), style: chico, textAlign: TextAlign.right),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
            child: Buscador(
              hint: 'Nombre, clave o código',
              onChanged: (t) => setState(() => _busqueda = t),
              onEscanear: _escanear,
            ),
          ),
          Expanded(
            child: resultados.isEmpty
                ? const Center(child: Text('No hay productos con esa búsqueda.'))
                : ListView.builder(
                    padding: const EdgeInsets.only(bottom: 12),
                    itemCount: tarjetas.length,
                    itemBuilder: (_, i) => ruta.variantes(tarjetas[i].first).isEmpty
                        ? _fila(ruta, moneda, tarjetas[i].first)
                        : _filaVariantes(ruta, moneda, tarjetas[i]),
                  ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
          child: BotonGrande(
            icono: Icons.shopping_cart_checkout,
            texto: piezas == 0
                ? 'Agregue productos'
                : '${piezas == 1 ? '1 producto' : '$piezas productos'} · ${moneda(total)} · Revisar',
            onPressed: piezas == 0 || _enviando || !abierta ? null : _revisar,
          ),
        ),
      ),
    );
  }
}

/// Después de un pedido de contado: lo que entrega el cliente, su cambio y, si está activado, el cobro como
/// anticipo del pedido.
class _CobroAlVender extends StatefulWidget {
  const _CobroAlVender({
    required this.motor,
    required this.visitaId,
    required this.pedidoUuid,
    required this.total,
    required this.moneda,
    required this.config,
  });

  final Motor motor;
  final int visitaId;
  final String pedidoUuid;
  final double total;
  final Moneda moneda;
  final Map config;

  @override
  State<_CobroAlVender> createState() => _CobroAlVenderState();
}

class _CobroAlVenderState extends State<_CobroAlVender> {
  final _recibido = TextEditingController();
  final _referencia = TextEditingController();
  final _manual = FocusNode();
  int? _diario;

  List<Map> get _diarios => ((widget.config['diarios'] as List?) ?? const []).whereType<Map>().toList();
  bool get _registra => widget.config['cobro_venta'] == 'anticipo';
  Map? get _diarioElegido => _diarios.where((d) => d['id'] == _diario).firstOrNull;
  bool get _hayEfectivo => _diarios.any((d) => d['efectivo'] == true);

  /// Con transferencia o tarjeta no hay cambio: se cobra el total con su referencia. Si Odoo no tiene ninguna forma
  /// de cobro en efectivo, igual se captura con cuánto paga y el cambio (y se avisa que falta Efectivo).
  bool get _esTransferencia => _registra && _hayEfectivo && _diarioElegido?['efectivo'] == false;

  @override
  void initState() {
    super.initState();
    final efectivo = _diarios.where((d) => d['efectivo'] == true);
    _diario = efectivo.isNotEmpty ? efectivo.first['id'] as int : _diarios.firstOrNull?['id'] as int?;
  }

  @override
  void dispose() {
    _recibido.dispose();
    _referencia.dispose();
    _manual.dispose();
    super.dispose();
  }

  Future<void> _registrar() async {
    final recibido = double.tryParse(_recibido.text.replaceAll(',', '')) ?? 0;
    final monto = widget.moneda.redondear(
      _esTransferencia ? widget.total : (recibido < widget.total ? recibido : widget.total),
    );
    if (_diario == null) {
      avisar(
        context,
        'No hay formas de cobro configuradas. En Odoo: Ajustes › Venta en ruta › Formas de cobro.',
        error: true,
      );
      return;
    }
    if (monto <= 0) {
      avisar(context, 'Escriba cuánto recibió.', error: true);
      return;
    }
    if (_esTransferencia && widget.config['a_bordo'] == true && _referencia.text.trim().isEmpty) {
      avisar(context, 'Escriba la referencia de la transferencia.', error: true);
      return;
    }
    try {
      await widget.motor.registrar('anticipo', {
        'visita_id': widget.visitaId,
        'pedido_uuid': widget.pedidoUuid,
        'journal_id': _diario,
        'monto': monto,
        'referencia': _referencia.text.trim(),
      });
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) avisar(context, textoError(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recibido = double.tryParse(_recibido.text.replaceAll(',', '')) ?? 0;
    final cambio = recibido - widget.total;
    return AlertDialog(
      title: Text('Total ${widget.moneda(widget.total)}'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_registra && _diarios.length == 1)
              Align(
                alignment: Alignment.centerLeft,
                child: Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 12),
                  child: Text('Forma de pago: ${_diarios.first['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ),
            if (_registra && _diarios.isNotEmpty && !_hayEfectivo)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text(
                  'En Odoo no hay forma de cobro en efectivo para la ruta. Agréguela en Ajustes › Venta en ruta › '
                  'Formas de cobro.',
                  key: ValueKey('falta_efectivo'),
                  style: TextStyle(color: naranjaOdai),
                ),
              ),
            if (_registra && _diarios.length > 1) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: _diario,
                decoration: const InputDecoration(labelText: 'Forma de pago'),
                items: [for (final d in _diarios) DropdownMenuItem(value: d['id'] as int, child: Text('${d['name']}'))],
                onChanged: (x) => setState(() => _diario = x),
              ),
              const SizedBox(height: 16),
            ],
            if (_registra && _diarios.isEmpty)
              const Text(
                'No hay formas de cobro configuradas en Odoo (Ajustes › Venta en ruta).',
                style: TextStyle(color: Colors.red),
              ),
            if (!_esTransferencia) ...[
              const Align(alignment: Alignment.centerLeft, child: Text('¿Con cuánto paga?')),
              const SizedBox(height: 8),
              MontosRapidos(
                total: widget.total,
                moneda: widget.moneda.call,
                onElegir: (m) => setState(() => _recibido.text = m.toStringAsFixed(2)),
                onManual: () => setState(() {
                  _recibido.clear();
                  _manual.requestFocus();
                }),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _recibido,
                focusNode: _manual,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(labelText: 'Recibido'),
                onChanged: (_) => setState(() {}),
              ),
            ],
            if (!_esTransferencia && recibido > 0)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(cambio >= 0 ? 'Cambio ${widget.moneda(cambio)}' : 'Faltan ${widget.moneda(-cambio)}'),
              ),
            if (_registra && _esTransferencia) ...[
              const SizedBox(height: 16),
              TextField(
                controller: _referencia,
                decoration: const InputDecoration(labelText: 'Referencia de la transferencia'),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(_registra ? 'Después' : 'Listo')),
        if (_registra) FilledButton(onPressed: _registrar, child: const Text('Registrar cobro')),
      ],
    );
  }
}
