import 'package:flutter/material.dart';

import '../api.dart';
import '../base_local.dart';
import '../motor.dart';
import '../ruta.dart';
import '../tema.dart';
import '../ticket.dart';
import 'comun.dart';

/// Tras guardar un pedido, cobro o devolución: ofrece imprimir o compartir su ticket (si el vendedor no lo apagó).
Future<void> ofrecerTicket(BuildContext context, Motor motor, String uuid) async {
  // Sin impresora ni WhatsApp posibles (en las pruebas, por ejemplo) no se pregunta.
  if (motor.plataforma == null || !await motor.preguntarTicket() || !context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (_) => _HojaTicket(motor: motor, uuid: uuid, despuesDeGuardar: true),
  );
}

/// Imprimir o compartir el ticket de una operación de la cola.
Future<void> abrirTicket(BuildContext context, Motor motor, String uuid) => showModalBottomSheet<void>(
  context: context,
  showDragHandle: true,
  builder: (_) => _HojaTicket(motor: motor, uuid: uuid),
);

class _HojaTicket extends StatefulWidget {
  const _HojaTicket({required this.motor, required this.uuid, this.despuesDeGuardar = false});

  final Motor motor;
  final String uuid;
  final bool despuesDeGuardar;

  @override
  State<_HojaTicket> createState() => _HojaTicketState();
}

class _HojaTicketState extends State<_HojaTicket> {
  String? _haciendo;
  String? _error;
  Impresora? _impresora;

  @override
  void initState() {
    super.initState();
    widget.motor.impresora().then((i) {
      if (mounted) setState(() => _impresora = i);
    });
  }

  Future<void> _hacer(String que, Future<String?> Function() accion) async {
    setState(() {
      _haciendo = que;
      _error = null;
    });
    try {
      final aviso = await accion();
      if (!mounted) return;
      if (aviso != null) avisar(context, aviso);
      Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => _error = textoError(e));
    } finally {
      if (mounted) setState(() => _haciendo = null);
    }
  }

  Future<void> _imprimir() async {
    var impresora = _impresora;
    if (impresora == null) {
      impresora = await elegirImpresora(context, widget.motor);
      if (impresora == null || !mounted) return;
      setState(() => _impresora = impresora);
    }
    await _hacer('imprimir', () async {
      final t = await widget.motor.ticket(widget.uuid);
      await widget.motor.imprimir(t);
      return t.provisional
          ? 'Sin señal: se imprimió un ticket provisional. El definitivo sale cuando suba a Odoo.'
          : null;
    });
  }

  Future<void> _compartir() => _hacer('compartir', () async {
    final plataforma = widget.motor.plataforma;
    try {
      final t = await widget.motor.ticket(widget.uuid, pdf: true);
      final pdf = t.pdf;
      if (pdf == null) throw ApiError('datos', 'Odoo no mandó el PDF.');
      await plataforma?.compartirPdf(t.nombre, pdf);
      return null;
    } on ApiError catch (e) {
      if (e.codigo != 'sin_senal') rethrow;
      // Sin señal no hay PDF: se manda el ticket como texto (el último de Odoo o el provisional).
      final t = await widget.motor.ticket(widget.uuid);
      await plataforma?.compartirTexto(t.texto.join('\n'));
      return t.provisional ? 'Sin señal: se compartió un ticket provisional en texto.' : 'Sin señal: se compartió en texto.';
    }
  });

  @override
  Widget build(BuildContext context) {
    final ocupado = _haciendo != null;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Ticket', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(
              _impresora == null ? 'Sin impresora elegida' : 'Impresora: ${_impresora!.nombre}',
              style: const TextStyle(color: Colors.black54),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(_error!, key: const ValueKey('ticket_error'), style: const TextStyle(color: Colors.red)),
              ),
            const SizedBox(height: 12),
            BotonGrande(
              icono: Icons.print,
              texto: _haciendo == 'imprimir' ? 'Imprimiendo...' : 'Imprimir',
              onPressed: ocupado ? null : _imprimir,
            ),
            BotonGrande(
              icono: Icons.share,
              texto: _haciendo == 'compartir' ? 'Preparando PDF...' : 'Compartir PDF por WhatsApp',
              tono: true,
              onPressed: ocupado ? null : _compartir,
            ),
            Row(children: [
              TextButton.icon(
                onPressed: ocupado
                    ? null
                    : () async {
                        final i = await elegirImpresora(context, widget.motor);
                        if (i != null && mounted) setState(() => _impresora = i);
                      },
                icon: const Icon(Icons.bluetooth),
                label: const Text('Cambiar impresora'),
              ),
              const Spacer(),
              TextButton(
                onPressed: ocupado ? null : () => Navigator.pop(context),
                child: Text(widget.despuesDeGuardar ? 'Ahora no' : 'Cerrar'),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}

/// Elige la impresora entre las vinculadas por Bluetooth en el celular y la guarda. Devuelve la elegida o null.
Future<Impresora?> elegirImpresora(BuildContext context, Motor motor) async {
  final plataforma = motor.plataforma;
  if (plataforma == null) {
    avisar(context, 'Este celular no puede imprimir.', error: true);
    return null;
  }
  List<Impresora> lista;
  try {
    lista = await plataforma.impresoras();
  } catch (e) {
    if (context.mounted) avisar(context, textoError(e), error: true);
    return null;
  }
  if (!context.mounted) return null;
  final actual = await motor.impresora();
  if (!context.mounted) return null;
  final elegida = await showDialog<Impresora>(
    context: context,
    builder: (c) => SimpleDialog(
      title: const Text('Impresora'),
      children: [
        if (lista.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 24, vertical: 8),
            child: Text(
              'No hay impresoras vinculadas. Prenda la impresora y vincúlela en Ajustes del celular › Bluetooth; '
              'luego vuelva aquí.',
            ),
          ),
        for (final i in lista)
          ListTile(
            key: ValueKey('impresora_${i.direccion}'),
            leading: Icon(
              i.direccion == actual?.direccion ? Icons.radio_button_checked : Icons.radio_button_unchecked,
              color: moradoOdai,
            ),
            title: Text(i.nombre),
            subtitle: Text(i.direccion),
            onTap: () => Navigator.pop(c, i),
          ),
      ],
    ),
  );
  if (elegida != null) await motor.elegirImpresora(elegida);
  return elegida;
}

/// Los tickets del celular: pedidos, cobros y devoluciones (de un cliente si se da [visitaId]), y la impresora.
class PantallaTickets extends StatefulWidget {
  const PantallaTickets({super.key, required this.motor, this.visitaId, this.titulo = 'Tickets'});

  final Motor motor;
  final int? visitaId;
  final String titulo;

  @override
  State<PantallaTickets> createState() => _PantallaTicketsState();
}

class _PantallaTicketsState extends State<PantallaTickets> {
  List<Operacion> _ops = const [];
  Map<int, String> _clientes = const {};
  Moneda _moneda = const Moneda();
  Impresora? _impresora;
  bool _acentos = true;
  bool _preguntar = true;
  bool _cargado = false;

  @override
  void initState() {
    super.initState();
    widget.motor.addListener(_cargar);
    _cargar();
  }

  @override
  void dispose() {
    widget.motor.removeListener(_cargar);
    super.dispose();
  }

  Future<void> _cargar() async {
    final m = widget.motor;
    final ops = await m.operacionesConTicket(visitaId: widget.visitaId);
    final ruta = await Ruta.cargar(m);
    final clientes = <int, String>{};
    Moneda? moneda;
    for (final j in ruta.jornadas) {
      final id = (j['jornada'] as Map?)?['id'];
      if (id is int) moneda ??= ruta.moneda(id);
      for (final v in ((j['visitas'] as List?) ?? const []).whereType<Map>()) {
        if (v['id'] is int) clientes[v['id'] as int] = '${v['cliente'] ?? ''}';
      }
    }
    final impresora = await m.impresora();
    final acentos = await m.ticketConAcentos();
    final preguntar = await m.preguntarTicket();
    if (!mounted) return;
    setState(() {
      _ops = ops;
      _clientes = clientes;
      _moneda = moneda ?? const Moneda();
      _impresora = impresora;
      _acentos = acentos;
      _preguntar = preguntar;
      _cargado = true;
    });
  }

  String _hora(String capturado) {
    final utc = DateTime.tryParse('${capturado.replaceFirst(' ', 'T')}Z');
    if (utc == null) return capturado;
    final l = utc.toLocal();
    String dos(int n) => n.toString().padLeft(2, '0');
    return '${dos(l.day)}/${dos(l.month)} ${dos(l.hour)}:${dos(l.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.motor;
    return Scaffold(
      appBar: CabeceraOdai(titulo: widget.titulo),
      bottomNavigationBar: const PieOdai(),
      body: Column(children: [
        BarraAcciones(motor: m, acciones: [
          Accion(Icons.bluetooth, 'Elegir impresora', () async {
            await elegirImpresora(context, m);
            await _cargar();
          }, principal: true),
        ]),
        Expanded(
          child: !_cargado
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 16),
                  children: [
                    Card(
                      child: Column(children: [
                        ListTile(
                          leading: const Icon(Icons.print, color: moradoOdai),
                          title: Text(_impresora?.nombre ?? 'Sin impresora elegida'),
                          subtitle: const Text('Impresora térmica Bluetooth de 58 u 80 mm (la que tenga su ruta)'),
                        ),
                        SwitchListTile(
                          key: const ValueKey('ticket_acentos'),
                          title: const Text('Imprimir acentos y ñ'),
                          subtitle: const Text('Apáguelo si la impresora los muestra como signos raros'),
                          value: _acentos,
                          onChanged: (v) async {
                            await m.elegirTicketConAcentos(v);
                            await _cargar();
                          },
                        ),
                        SwitchListTile(
                          key: const ValueKey('ticket_preguntar'),
                          title: const Text('Ofrecer el ticket al guardar'),
                          subtitle: const Text('Al terminar un pedido, cobro o devolución'),
                          value: _preguntar,
                          onChanged: (v) async {
                            await m.elegirPreguntarTicket(v);
                            await _cargar();
                          },
                        ),
                      ]),
                    ),
                    const SizedBox(height: 8),
                    if (_ops.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(24),
                        child: Text('Aún no hay pedidos, cobros ni devoluciones en el celular.', textAlign: TextAlign.center),
                      ),
                    for (final op in _ops) _renglon(op),
                  ],
                ),
        ),
      ]),
    );
  }

  Widget _renglon(Operacion op) {
    final monto = op.datos['total'] ?? op.datos['monto'];
    final visita = op.datos['visita_id'];
    final cliente = visita is int ? (_clientes[visita] ?? '') : '';
    final (estado, color) = switch (op.estado) {
      EstadoCola.hecho => ('En Odoo', Colors.green),
      EstadoCola.pendiente => ('Por subir', naranjaOdai),
      _ => ('No aceptado', Colors.red),
    };
    return Card(
      child: ListTile(
        key: ValueKey('ticket_${op.uuid}'),
        title: Text([
          nombreTipoTicket[op.tipo] ?? op.tipo,
          if (monto is num) _moneda(monto),
        ].join(' · ')),
        subtitle: Text([if (cliente.isNotEmpty) cliente, '${_hora(op.capturado)} · $estado'].join('\n')),
        isThreeLine: cliente.isNotEmpty,
        trailing: Icon(Icons.receipt_long, color: color),
        enabled: op.estado == EstadoCola.hecho || op.estado == EstadoCola.pendiente,
        onTap: () => abrirTicket(context, widget.motor, op.uuid),
      ),
    );
  }
}
