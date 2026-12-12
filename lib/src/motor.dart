import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';

import 'almacen.dart';
import 'api.dart';
import 'base_local.dart';
import 'marca.dart';
import 'pin.dart';
import 'ruta.dart';
import 'ticket.dart';
import 'ticket_local.dart';
import 'ubicacion.dart';
import 'version.dart';

/// Lo que se guarda en la base local sobre el estado del celular (clave `estado`).
const _claveEstado = 'estado';

/// Partes de la bajada que se guardan tal cual. `null` en la respuesta significa "sin cambios".
const partesBajada = [
  'jornadas',
  'catalogo',
  'listas',
  'iva',
  'visita_lista',
  'facturas',
  'motivos',
  'rutas',
  'frases',
  'existencias',
  'logo',
  'marcas',
];

/// Lo que cierra la atención a un cliente: al guardarlo se marca la salida de la visita con hora y GPS.
const tiposDeSalida = {'pedido', 'sin_venta', 'cobro', 'anticipo', 'entrega', 'devolucion'};

/// Tipos que venden o cobran: necesitan permiso vigente para trabajar sin señal.
const tiposDeVenta = {'pedido', 'anticipo', 'cobro', 'entrega', 'devolucion'};

/// Fallas de PIN sin espera; desde aquí cada falla obliga a esperar más (ver [esperaTrasFallas]).
const maxIntentosPin = 5;

/// Fallas de PIN con las que el celular queda bloqueado hasta que el supervisor lo libere (si Odoo no dice otra).
const pinFallasMaxPorOmision = 10;

/// PIN que se adivina pronto: todos iguales o seguidos (123456, 654321).
bool pinFacil(String pin) =>
    RegExp(r'^(\d)\1+$').hasMatch(pin) || '0123456789'.contains(pin) || '9876543210'.contains(pin);

/// Cuánto esperar antes del siguiente intento tras [fallas] PIN equivocados seguidos.
Duration esperaTrasFallas(int fallas) {
  if (fallas < maxIntentosPin) return Duration.zero;
  const minutos = [1, 2, 5, 15];
  final i = fallas - maxIntentosPin;
  return Duration(minutes: i < minutos.length ? minutos[i] : 30);
}

/// Cuánto se tolera que el reloj del celular vaya atrás de la hora más alta que ya vio.
const toleranciaReloj = Duration(minutes: 10);

DateTime? leerHoraOdoo(Object? valor) {
  if (valor is! String || valor.isEmpty) return null;
  return DateTime.tryParse('${valor.replaceFirst(' ', 'T')}Z');
}

/// El corazón de la app: emparejamiento, PIN, permiso para trabajar sin señal, comandos del supervisor, cola y
/// sincronización. Las pantallas solo leen su estado y llaman a sus métodos.
class Motor extends ChangeNotifier {
  Motor({
    required this.almacen,
    required this.abrirBase,
    this.borrarBase,
    this.crearApi,
    DateTime Function()? reloj,
    this.permitirHttp = false,
    this.plataforma,
  }) : reloj = reloj ?? DateTime.now;

  /// Zona horaria, impresora Bluetooth y compartir (en pruebas, una de mentira o ninguna).
  final Plataforma? plataforma;

  final Almacen almacen;

  /// Abre (o crea) la base local cifrada con la llave dada.
  final Future<BaseLocal> Function(String llave) abrirBase;

  /// Borra el archivo de la base local (comando "borrar").
  final Future<void> Function()? borrarBase;

  /// Para pruebas: cómo crear el cliente de la API.
  final Api Function(String url, String db, String? token)? crearApi;

  final DateTime Function() reloj;

  /// Solo en modo desarrollo se permite `http://`.
  final bool permitirHttp;

  BaseLocal? base;
  Cola? cola;
  Api? api;

  // Estado visible
  bool listo = false;
  bool noAutorizado = false;
  bool desbloqueado = false;
  bool sincronizando = false;
  String? ultimoError;
  int pendientes = 0;
  Map<String, Object?> _estado = {};

  bool get emparejado => api?.token != null;

  Map<String, Object?> get sesion => (_estado['sesion'] as Map?)?.cast<String, Object?>() ?? const {};
  String get nombreVendedor => ((sesion['usuario'] as Map?)?['nombre'] as String?) ?? '';
  String get nombreEmpresa => ((sesion['empresa'] as Map?)?['nombre'] as String?) ?? '';
  DatosPin? get pin => DatosPin.desdeJson(_estado['pin']);
  bool get bloqueado => _estado['bloqueado'] == true;
  /// Fallas de PIN seguidas (solo las borra el PIN correcto, un PIN nuevo o el supervisor; no la señal).
  int get intentosPin => (_estado['intentos_pin'] as int?) ?? 0;

  /// Con cuántas fallas Odoo bloquea el celular (llega en el latido).
  int get pinFallasMax => (_estado['pin_fallas_max'] as num?)?.toInt() ?? pinFallasMaxPorOmision;

  /// Llegó al máximo de fallas: ya no deja intentar; Odoo bloquea el celular y el supervisor decide.
  bool get bloqueoPin => intentosPin >= pinFallasMax;

  /// Cuánto falta para poder intentar otra vez el PIN, o null si ya se puede.
  Duration? get esperaPin {
    final hasta = DateTime.tryParse('${_estado['pin_espera_hasta'] ?? ''}');
    if (hasta == null) return null;
    final falta = hasta.difference(reloj().toUtc());
    // Una espera más larga que la máxima es un reloj movido hacia atrás: se cuenta desde ahora.
    if (falta > const Duration(minutes: 30)) {
      _estado['pin_espera_hasta'] = reloj().toUtc().add(const Duration(minutes: 30)).toIso8601String();
      return const Duration(minutes: 30);
    }
    return falta > Duration.zero ? falta : null;
  }

  void _pinLibre() {
    _estado
      ..['intentos_pin'] = 0
      ..remove('pin_espera_hasta');
  }
  DateTime? get trabajarHasta => leerHoraOdoo(_estado['trabajar_hasta']);
  DateTime? get ultimaSync => leerHoraOdoo(_estado['ultima_sync']);
  String get nivelLicencia => ((_estado['licencia'] as Map?)?['nivel'] as String?) ?? 'ok';
  String get mensajeLicencia => ((_estado['licencia'] as Map?)?['mensaje'] as String?) ?? '';
  String get versionMinima => (_estado['version_minima'] as String?) ?? '1.0.0';

  /// Versión nueva que subió el supervisor en Odoo: `{id, version, notas, obligatoria}`, o null.
  Map? get actualizacion {
    final a = _estado['actualizacion'];
    return a is Map && compararVersion(appVersion, '${a['version']}') < 0 ? a : null;
  }

  bool get debeActualizar => compararVersion(appVersion, versionMinima) < 0;

  /// El reloj del celular se atrasó respecto de la hora más alta que ya vio (para estirar el permiso).
  bool get relojAtrasado {
    final maxima = leerHoraOdoo(_estado['hora_maxima']);
    return maxima != null && reloj().toUtc().isBefore(maxima.subtract(toleranciaReloj));
  }

  /// Por qué no se puede vender ahora, o `null` si sí se puede.
  String? get motivoNoVender {
    if (bloqueado) {
      return 'El supervisor bloqueó este celular. Lo que capture se queda guardado aquí y se envía a Odoo cuando '
          'lo desbloqueen.';
    }
    if (noAutorizado) return 'Este celular ya no está autorizado. Pida al supervisor un código nuevo.';
    if (debeActualizar) return 'Actualice la app: Odoo pide la versión $versionMinima o mayor.';
    if (nivelLicencia == 'off') return mensajeLicencia.isEmpty ? 'Licencia vencida o no activada.' : mensajeLicencia;
    if (relojAtrasado) return 'La hora del celular está atrasada. Corríjala y conéctese.';
    final hasta = trabajarHasta;
    if (hasta == null || !reloj().toUtc().isBefore(hasta)) {
      return 'Lleva mucho tiempo sin señal. Conéctese para seguir vendiendo (puede consultar, pero no vender).';
    }
    return null;
  }

  bool get puedeVender => motivoNoVender == null;

  DateTime? _ultimaConexion;

  /// Hubo comunicación con Odoo hace poco: lo que se capture ahora se trata como "con señal" (Odoo puede
  /// rechazarlo en el momento); si no, como "sin señal" (ya se le vendió o cobró al cliente: nunca se rechaza
  /// por crédito ni por cobrar de más).
  bool get conSenal {
    final u = _ultimaConexion;
    return u != null && reloj().difference(u) < const Duration(minutes: 2);
  }

  // ---------------------------------------------------------------- inicio y emparejamiento

  Api _nuevaApi(String url, String db, String? token) =>
      crearApi?.call(url, db, token) ?? Api(url: url, db: db, token: token);

  Future<void> iniciar() async {
    final token = await almacen.leer(Claves.token);
    final url = await almacen.leer(Claves.url);
    if (token != null && url != null) {
      api = _nuevaApi(url, await almacen.leer(Claves.db) ?? '', token);
      await _abrir();
    }
    listo = true;
    notifyListeners();
  }

  Future<void> _abrir() async {
    base ??= await abrirBase(await llaveBaseLocal(almacen));
    cola = Cola(base!, reloj: reloj);
    _estado = ((await base!.leer(_claveEstado)) as Map?)?.cast<String, Object?>() ?? {};
    pendientes = await cola!.contarPendientes();
    await _actualizarMarca();
  }

  /// Nombre y logo de la empresa del Odoo para la cabecera y el pie.
  Future<void> _actualizarMarca() async {
    marcaEmpresa.value = Marca(nombre: nombreEmpresa, logo: logoDesdeBase64(await base?.leer('logo')));
  }

  Future<void> _guardarEstado() async {
    final ahora = horaOdoo(reloj());
    final maxima = _estado['hora_maxima'] as String?;
    if (maxima == null || ahora.compareTo(maxima) > 0) _estado['hora_maxima'] = ahora;
    await base!.escribir(_claveEstado, _estado);
  }

  /// Canjea el QR del supervisor por el token de este celular.
  Future<void> emparejar(String textoQr) async {
    final qr = DatosQr.leer(textoQr, permitirHttp: permitirHttp);
    var instalacion = await almacen.leer(Claves.idInstalacion);
    if (instalacion == null) {
      instalacion = const Uuid().v4();
      await almacen.escribir(Claves.idInstalacion, instalacion);
    }
    final nueva = _nuevaApi(qr.url, qr.db, null);
    final zona = await zonaCelular();
    final r = await nueva.emparejar(qr.codigo, {
      'modelo': '',
      'sistema': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
      'app_version': appVersion,
      'id_instalacion': instalacion,
      'zona': ?zona,
    });
    final token = r['token'];
    if (token is! String || token.isEmpty) throw ApiError('servidor', 'El servidor no entregó el acceso.');
    await almacen.escribir(Claves.url, qr.url);
    await almacen.escribir(Claves.db, qr.db);
    await almacen.escribir(Claves.token, token);
    nueva.token = token;
    api = nueva;
    await _abrir();
    final usuarioAnterior = (sesion['usuario'] as Map?)?['id'];
    final usuario = (r['usuario'] as Map?)?['id'];
    if (usuarioAnterior != null && usuarioAnterior != usuario) {
      // Otro vendedor: lo bajado del anterior ya no sirve. La cola se conserva; lo que no sea de este vendedor
      // Odoo lo rechaza y queda a la vista.
      for (final parte in partesBajada) {
        await base!.borrarDato(parte);
      }
    }
    _estado
      ..['sesion'] = {'usuario': r['usuario'], 'empresa': r['empresa'], 'dispositivo_id': r['dispositivo_id']}
      ..['pin'] = r['pin']
      ..['bloqueado'] = false
      ..['pin_fallas_max'] = r['pin_fallas_max'];
    _pinLibre();
    noAutorizado = false;
    desbloqueado = pin == null;
    await _guardarEstado();
    await _actualizarMarca();
    notifyListeners();
    unawaited(sincronizar());
  }

  // ---------------------------------------------------------------- PIN

  /// Valida el PIN sin señal. Desde [maxIntentosPin] fallas cada intento espera más; con [pinFallasMax] queda
  /// bloqueado hasta que el supervisor lo libere (la señal ya no lo desbloquea: Odoo recibe las fallas).
  Future<bool> desbloquear(String pinCapturado) async {
    final datos = pin;
    if (datos == null) {
      desbloqueado = true;
      notifyListeners();
      return true;
    }
    if (bloqueoPin || esperaPin != null) return false;
    if (await verificarPin(pinCapturado, datos)) {
      _pinLibre();
      desbloqueado = true;
    } else {
      final intentos = intentosPin + 1;
      _estado['intentos_pin'] = intentos;
      final espera = esperaTrasFallas(intentos);
      if (espera > Duration.zero) {
        _estado['pin_espera_hasta'] = reloj().toUtc().add(espera).toIso8601String();
      }
    }
    await _guardarEstado();
    notifyListeners();
    // Odoo se entera de las fallas en cuanto haya señal.
    if (!desbloqueado) unawaited(sincronizar());
    return desbloqueado;
  }

  /// El PIN que tiene es temporal (lo puso el supervisor): hay que cambiarlo por uno propio.
  bool get pinTemporal => (_estado['pin'] as Map?)?['temporal'] == true;

  /// El vendedor pone su propio PIN. Se cifra en el celular; Odoo solo recibe la sal y el hash. Necesita señal.
  Future<void> cambiarPin(String nuevo) async {
    if (!RegExp(r'^\d{6}$').hasMatch(nuevo)) throw ApiError('datos', 'El PIN debe tener 6 números.');
    if (pinFacil(nuevo)) throw ApiError('datos', 'Ese PIN es muy fácil de adivinar. Elija otro.');
    if (api == null) throw ApiError('datos', 'El celular no está conectado a Odoo.');
    final iteraciones = pin?.iteraciones ?? 120000;
    final sal = nuevaSal();
    final hash = await Isolate.run(() => pbkdf2Sha256Hex(nuevo, sal, iteraciones));
    final Map<String, Object?> r;
    try {
      r = await api!.llamar('pin', {'sal': sal, 'hash': hash});
    } on SinSenal {
      throw ApiError('sin_senal', 'Necesita señal para cambiar el PIN. Intente donde haya internet.');
    }
    _estado['pin'] = r['pin'];
    _pinLibre();
    desbloqueado = true;
    await _guardarEstado();
    notifyListeners();
  }

  /// Olvidó su PIN: avisa al supervisor. El PIN temporal que él asigne llega al sincronizar.
  Future<String> solicitarPin() async {
    if (api == null) throw ApiError('datos', 'El celular no está conectado a Odoo.');
    try {
      final r = await api!.llamar('solicitar_pin', {});
      return '${r['mensaje'] ?? 'Listo. Su supervisor ya tiene el aviso.'}';
    } on SinSenal {
      throw ApiError('sin_senal', 'Necesita señal para pedir un PIN nuevo. Si no hay, pida al supervisor un QR nuevo.');
    }
  }

  void bloquearPantalla() {
    if (pin == null) return;
    desbloqueado = false;
    notifyListeners();
  }

  // ---------------------------------------------------------------- lo que hace el vendedor

  /// Guarda una operación en la cola (siempre primero en el celular) y trata de subirla.
  Future<String> registrar(String tipo, Map<String, Object?> datos) async {
    if (tiposDeVenta.contains(tipo) && !puedeVender) {
      throw ApiError('datos', motivoNoVender!);
    }
    final visitaId = datos['visita_id'];
    final marcaSalida = seguimiento && ubicador != null && tiposDeSalida.contains(tipo) && visitaId is int;
    if (visitaId is int && visitaId < 0) {
      // Cliente dado de alta sin señal: se liga a su alta, que Odoo procesa primero.
      final altas = (await cola!.pendientes(limite: 100000)).where((o) => o.tipo == 'cliente_nuevo');
      final alta = altas.where((o) => Ruta.idProvisional(o.uuid) == visitaId).firstOrNull;
      if (alta != null) {
        datos = {...datos, 'visita_uuid': alta.uuid}..remove('visita_id');
      } else {
        // Odoo ya lo creó: se usa la visita real.
        final hecha = (await cola!.altasHechas()).where((o) => Ruta.idProvisional(o.uuid) == visitaId).firstOrNull;
        final real = hecha?.resultado?['visita_id'];
        if (real is! int) throw ApiError('datos', 'El cliente nuevo ya no está en el celular. Sincronice.');
        datos = {...datos, 'visita_id': real};
      }
    }
    if (datos['sin_senal'] == true && _estado['ultimo_contacto'] is String) {
      // Desde cuándo no hay comunicación: Odoo distingue un "sin señal" de horas de uno de pocos minutos.
      datos = {...datos, 'sin_senal_desde': _estado['ultimo_contacto']};
    }
    final uuid = await cola!.agregar(tipo, datos);
    pendientes = await cola!.contarPendientes();
    notifyListeners();
    if (marcaSalida) {
      unawaited(marcarVisita(visitaId, 'salida'));
    } else {
      unawaited(sincronizar());
    }
    return uuid;
  }

  /// Sale hoy con otra de sus rutas (una ruta es una salida). Necesita señal: Odoo suelta la jornada preparada y
  /// abre la de [rutaId]. Devuelve el mensaje para el vendedor; si Odoo no la acepta, lanza [ApiError].
  Future<String> salirConRuta(int rutaId) async {
    final uuid = await registrar('abrir', {'ruta_id': rutaId});
    await sincronizar();
    final op = await cola!.buscar(uuid);
    switch (op?.estado) {
      case EstadoCola.hecho:
        return '${op!.resultado?['mensaje'] ?? 'Listo.'}';
      case EstadoCola.rechazado:
      case EstadoCola.error:
        await cola!.marcarVista(uuid);
        throw ApiError('datos', op!.mensaje ?? 'Odoo no aceptó el cambio de ruta.');
      default:
        return 'Sin señal: el cambio de ruta se hará en cuanto haya señal. Mientras, siga con la ruta que tiene.';
    }
  }

  // ---------------------------------------------------------------- tickets

  static const _maxTicketsGuardados = 60;

  /// Pedidos, cobros y devoluciones del celular (los más recientes primero), para imprimir o compartir su ticket.
  Future<List<Operacion>> operacionesConTicket({int? visitaId, int limite = 80}) async {
    final ops = await cola?.conTicket(tiposConTicket.keys, limite: visitaId == null ? limite : 500) ?? const [];
    if (visitaId == null) return ops;
    return ops.where((o) => o.datos['visita_id'] == visitaId).take(limite).toList();
  }

  /// El ticket de una operación de la cola. Lo arma Odoo al papel de la ruta (58 u 80 mm); si la operación aún no
  /// sube, primero sincroniza. Sin señal se reimprime el último que bajó (el PDF siempre necesita señal).
  Future<Ticket> ticket(String uuid, {bool pdf = false}) async {
    var op = await cola?.buscar(uuid);
    if (op == null) throw ApiError('datos', 'Esa operación ya no está en el celular.');
    final tipo = tiposConTicket[op.tipo];
    if (tipo == null) throw ApiError('datos', 'Esa operación no tiene ticket.');
    if (op.estado == EstadoCola.pendiente) {
      await sincronizar();
      op = await cola!.buscar(uuid) ?? op;
    }
    final guardados = ((await base!.leer('tickets')) as Map?)?.cast<String, Object?>() ?? <String, Object?>{};
    final guardado = guardados[uuid];
    switch (op.estado) {
      case EstadoCola.pendiente:
        if (!pdf) return ticketProvisional(op);
        throw ApiError('sin_senal',
            'El ticket sale en cuanto ${nombreTipoTicket[op.tipo]?.toLowerCase() ?? 'la operación'} suba a Odoo. '
                'Está guardado en el celular; intente de nuevo donde haya señal.');
      case EstadoCola.rechazado:
      case EstadoCola.error:
        throw ApiError('datos', 'Odoo no aceptó esta operación: no tiene ticket.');
    }
    final id = op.resultado?['id'];
    if (id is! int) throw ApiError('datos', 'Odoo no devolvió el documento de esta operación.');
    try {
      final t = Ticket.desdeJson(await api!.ticket(tipo, id, pdf: pdf));
      guardados
        ..remove(uuid)
        ..[uuid] = t.paraGuardar();
      await base!.escribir('ticket_ancho', t.ancho);
      while (guardados.length > _maxTicketsGuardados) {
        guardados.remove(guardados.keys.first);
      }
      await base!.escribir('tickets', guardados);
      return t;
    } on ApiError catch (e) {
      if (e.status == 404) throw ApiError('servidor', 'Odoo aún no saca tickets: pida que actualicen Venta en ruta.', 404);
      rethrow;
    } on SinSenal {
      if (!pdf && guardado is Map) return Ticket.desdeJson(guardado);
      if (!pdf) return ticketProvisional(op);
      throw ApiError('sin_senal', pdf
          ? 'Necesita señal para compartir el ticket en PDF.'
          : 'Necesita señal para sacar el ticket la primera vez. Después se puede reimprimir sin señal.');
    }
  }

  /// Ticket armado en el celular con lo capturado (sin folio), del ancho del último que mandó Odoo.
  Future<Ticket> ticketProvisional(Operacion op) async {
    final ancho = (await base?.leer('ticket_ancho') as num?)?.toInt() ?? 32;
    return ticketLocal(op, await Ruta.cargar(this), empresa: nombreEmpresa, vendedor: nombreVendedor, ancho: ancho);
  }

  /// La impresora Bluetooth que eligió el vendedor (se guarda en el celular).
  Future<Impresora?> impresora() async => Impresora.desdeJson(await base?.leer('impresora'));

  Future<void> elegirImpresora(Impresora? impresora) async {
    if (impresora == null) {
      await base?.borrarDato('impresora');
    } else {
      await base?.escribir('impresora', impresora.aJson());
    }
  }

  /// La impresora muestra bien los acentos y la ñ (si no, se imprimen sin acento).
  Future<bool> ticketConAcentos() async => (await base?.leer('ticket_acentos')) != false;

  Future<void> elegirTicketConAcentos(bool si) async {
    await base?.escribir('ticket_acentos', si);
  }

  /// Al guardar un pedido, cobro o devolución, preguntar si imprime o comparte el ticket.
  Future<bool> preguntarTicket() async => (await base?.leer('ticket_preguntar')) != false;

  Future<void> elegirPreguntarTicket(bool si) async {
    await base?.escribir('ticket_preguntar', si);
  }

  /// Manda el ticket a la impresora Bluetooth elegida.
  Future<void> imprimir(Ticket ticket) async {
    final i = await impresora();
    if (i == null) throw ApiError('impresora', 'Primero elija la impresora.');
    if (plataforma == null) throw ApiError('datos', 'Este celular no puede imprimir.');
    await plataforma!.imprimir(i.direccion, escPos(ticket.texto, acentos: await ticketConAcentos(), ancho: ticket.ancho));
  }

  // ---------------------------------------------------------------- ubicación

  /// De dónde sale la ubicación del celular (en pruebas, una fija o ninguna).
  Ubicador? ubicador;

  /// Odoo tiene el seguimiento GPS (módulo aparte) para la jornada en ruta. Sin él no se pide ubicación, no se marcan
  /// llegadas ni salidas y no se guarda recorrido. Lo actualiza [revisarRecorrido].
  bool seguimiento = false;

  final Set<int> _llegadas = {};

  /// Llegada o salida de una visita con su hora y la ubicación del celular. Sin permiso o sin GPS se manda sin
  /// coordenadas (Odoo la marca "sin ubicación"); nunca detiene al vendedor.
  Future<void> marcarVisita(int visitaId, String evento, {DateTime? momento}) async {
    if (cola == null || !seguimiento) return;
    if (evento == 'llegada' && !_llegadas.add(visitaId)) return;
    final cuando = momento ?? reloj();
    final p = await ubicador?.actual();
    try {
      await registrar('gps', {
        'visita_id': visitaId,
        'evento': evento,
        'momento': cuando.toUtc().toIso8601String(),
        if (p != null) ...{'lat': p.lat, 'lon': p.lon, 'precision': p.precision},
      });
    } catch (_) {
      // Un cliente nuevo que ya no está en el celular, por ejemplo: la ubicación no es crítica.
    }
  }

  /// La llegada ya se mandó (en esta sesión, en la cola o ya en Odoo).
  bool llegadaMarcada(int visitaId) => _llegadas.contains(visitaId);

  /// Fija la ubicación del cliente donde está parado el vendedor. Devuelve false si el celular no la dio.
  Future<bool> fijarUbicacion(int visitaId) async {
    if (!seguimiento) return false;
    final p = await ubicador?.actual();
    if (p == null) return false;
    await registrar('ubicacion', {'visita_id': visitaId, 'lat': p.lat, 'lon': p.lon, 'precision': p.precision});
    return true;
  }

  // ---------------------------------------------------------------- recorrido

  Timer? _recorrido;
  int? _recorridoJornada;
  final List<Posicion> _puntos = [];
  Posicion? _ultimoPunto;
  DateTime? _puntosDesde;

  /// Con la app abierta y la jornada en ruta, guarda un punto cada [cada] o al moverse [metros]; los manda en
  /// grupos a Odoo con la cola. Se detiene sola al cerrar la jornada o al salir de la app.
  void iniciarRecorrido(int jornadaId, {required Duration cada, int metros = 100}) {
    if (_recorrido != null && _recorridoJornada == jornadaId) return;
    detenerRecorrido();
    if (cada <= Duration.zero || ubicador == null || !seguimiento) return;
    _recorridoJornada = jornadaId;
    final revisar = cada < const Duration(seconds: 30) ? cada : const Duration(seconds: 30);
    _recorrido = Timer.periodic(revisar, (_) => tomarPunto(cada: cada, metros: metros));
    unawaited(tomarPunto(cada: cada, metros: metros));
  }

  /// Un punto del recorrido (pública para las pruebas).
  Future<void> tomarPunto({required Duration cada, int metros = 100}) async {
    final p = await ubicador?.actual();
    if (p == null || _recorridoJornada == null) return;
    _ultimaPosicion = p;
    final u = _ultimoPunto;
    final toca =
        u == null || p.momento.difference(u.momento) >= cada || distanciaM(u.lat, u.lon, p.lat, p.lon) >= metros;
    if (!toca) return;
    final jornada = _recorridoJornada!;
    _ultimoPunto = p;
    _puntos.add(p);
    await _agregarAlTrayecto(jornada, p);
    _puntosDesde ??= reloj();
    if (_puntos.length >= 10 || reloj().difference(_puntosDesde!) >= const Duration(minutes: 5)) {
      await enviarPuntos();
    }
  }

  /// Manda a la cola los puntos guardados en memoria.
  Future<void> enviarPuntos() async {
    final jornada = _recorridoJornada;
    if (_puntos.isEmpty || jornada == null || cola == null) return;
    final lote = [for (final p in _puntos) p.paraOdoo()];
    _puntos.clear();
    _puntosDesde = null;
    await registrar('puntos', {'jornada_id': jornada, 'puntos': lote});
  }

  static const _maxTrayecto = 3000;

  /// El trayecto del día en el celular: los puntos del recorrido de la jornada, guardados en la base local para
  /// dibujarlos en el mapa aunque no haya señal o se haya cerrado la app.
  Future<List<Posicion>> trayecto(int jornadaId) async {
    final datos = await base?.leer('trayecto_$jornadaId');
    if (datos is! List) return const [];
    return [
      for (final d in datos.whereType<List>())
        if (d.length >= 3)
          Posicion(
            (d[0] as num).toDouble(),
            (d[1] as num).toDouble(),
            capturada: DateTime.fromMillisecondsSinceEpoch((d[2] as num).toInt()),
          ),
    ];
  }

  Future<void> _agregarAlTrayecto(int jornadaId, Posicion p) async {
    final b = base;
    if (b == null) return;
    final datos = await b.leer('trayecto_$jornadaId');
    final lista = datos is List ? List<Object?>.from(datos) : <Object?>[];
    lista.add([p.lat, p.lon, p.momento.millisecondsSinceEpoch]);
    await b.escribir(
      'trayecto_$jornadaId',
      lista.length > _maxTrayecto ? lista.sublist(lista.length - _maxTrayecto) : lista,
    );
  }

  void detenerRecorrido() {
    _recorrido?.cancel();
    _recorrido = null;
    unawaited(enviarPuntos().catchError((_) {}));
    _recorridoJornada = null;
    detenerEnVivo();
  }

  // ---------------------------------------------------------------- en vivo

  /// Cada cuántos segundos manda Odoo que vaya la posición en el latido (0: no mandarla). Llega en cada latido.
  int posicionCada = 0;

  Timer? _enVivo;
  int? _enVivoJornada;
  Posicion? _ultimaPosicion;

  /// La posición viaja en el latido solo con la app abierta, la jornada en ruta y el seguimiento de Odoo.
  bool get enVivo => _enVivo != null;

  /// Con la app abierta y la jornada en ruta, manda la posición en un latido cada [posicionCada] segundos para que
  /// la oficina vea al vendedor en el panel "En vivo". Se detiene al salir de la app o al cerrar la jornada.
  void iniciarEnVivo(int jornadaId) {
    if (_enVivo != null && _enVivoJornada == jornadaId) return;
    detenerEnVivo();
    if (posicionCada <= 0 || ubicador == null || !seguimiento) return;
    _enVivoJornada = jornadaId;
    _enVivo = Timer.periodic(Duration(seconds: math.max(posicionCada, 15)), (_) => latidoEnVivo());
  }

  void detenerEnVivo() {
    _enVivo?.cancel();
    _enVivo = null;
    _enVivoJornada = null;
  }

  /// Un latido con la posición (pública para las pruebas). Si ya hay una sincronización en curso no se encima: esa
  /// misma lleva la posición.
  Future<void> latidoEnVivo() async {
    if (_enVivoJornada == null || _enCurso != null) return;
    final p = await ubicador?.actual();
    if (p != null) _ultimaPosicion = p;
    await sincronizar(soloLatido: true);
  }

  /// La posición para el latido, si el envío en vivo está activo y es reciente.
  Map<String, Object?>? _posicionParaLatido() {
    final p = _ultimaPosicion;
    if (_enVivo == null || p == null) return null;
    final limite = Duration(seconds: math.max(posicionCada * 2, 120));
    return reloj().difference(p.momento).abs() > limite ? null : p.paraOdoo();
  }

  // ---------------------------------------------------------------- zona horaria

  String? _zona;

  Future<double?> _bateria() async {
    try {
      return await plataforma?.bateria();
    } catch (_) {
      return null;
    }
  }

  /// Zona horaria del celular (IANA). Odoo la usa para saber qué día es para el vendedor.
  Future<String?> zonaCelular() async => _zona ??= await plataforma?.zona();

  bool get grabandoRecorrido => _recorrido != null;

  /// Arranca o detiene el recorrido según la jornada en ruta que bajó de Odoo.
  Future<void> revisarRecorrido() async {
    if (base == null || !desbloqueado) return;
    final ruta = await Ruta.cargar(this);
    final id = ruta.jornadaEnRuta();
    final mapa = id == null ? const {} : ruta.mapa(id);
    seguimiento = id != null && ruta.seguimiento(id);
    if (id != null && seguimiento && posicionCada > 0) {
      iniciarEnVivo(id);
    } else {
      detenerEnVivo();
    }
    final cada = (mapa['punto_cada_s'] as num?)?.toInt() ?? 0;
    if (id == null || cada <= 0 || !seguimiento) {
      if (_recorrido != null) detenerRecorrido();
      await _segundoPlano(false);
      return;
    }
    iniciarRecorrido(
      id,
      cada: Duration(seconds: cada),
      metros: (mapa['punto_metros'] as num?)?.toInt() ?? 100,
    );
    await _segundoPlano(mapa['segundo_plano'] == true);
  }

  /// La oficina activó seguir la jornada con la app en segundo plano y Android lo permitió (aviso fijo prendido).
  /// Entonces salir de la app no detiene el recorrido ni la posición en vivo.
  bool segundoPlano = false;

  Future<void> _segundoPlano(bool prender) async {
    if (prender == segundoPlano || plataforma == null) return;
    segundoPlano = await plataforma!.seguimientoEnSegundoPlano(prender) && prender;
  }

  /// Al salir de la app: sin segundo plano, el recorrido se detiene (se reanuda al volver).
  void alSalirDeLaApp() {
    if (!segundoPlano) detenerRecorrido();
  }

  Future<Object?> dato(String clave) async => base?.leer(clave);

  /// Qué puede ver el vendedor en la pantalla del PIN (lo elige con el menú de tres puntos).
  static const tiposFrase = {
    'cita': 'Citas bíblicas',
    'proverbio': 'Proverbios',
    'frase': 'Frases',
    'todas': 'Todas',
  };

  /// Nombre de cada tipo en singular, para mostrarlo debajo del autor.
  static const tipoFraseSingular = {'cita': 'Cita bíblica', 'proverbio': 'Proverbio', 'frase': 'Frase'};

  Future<String> tipoFrase() async {
    final tipo = '${await dato('frases_tipo') ?? 'todas'}';
    return tiposFrase.containsKey(tipo) ? tipo : 'todas';
  }

  Future<void> elegirTipoFrase(String tipo) async {
    await base?.escribir('frases_tipo', tiposFrase.containsKey(tipo) ? tipo : 'todas');
  }

  /// Una cita bíblica, proverbio o frase al azar para la pantalla del PIN, del tipo que eligió el vendedor (bajan
  /// de Odoo y se ven sin señal). Nunca repite la última que se mostró, para que cada entrada traiga una nueva.
  Future<({String texto, String autor, String tipo})?> fraseAlAzar([math.Random? azar]) async {
    var frases =
        ((await dato('frases')) as List?)
            ?.whereType<Map>()
            .where((f) => '${f['texto'] ?? ''}'.trim().isNotEmpty)
            .toList() ??
        const <Map>[];
    final tipo = await tipoFrase();
    if (tipo != 'todas') {
      // Lo que bajó de un Odoo anterior (sin tipo) cuenta como frase.
      final delTipo = frases.where((f) => '${f['tipo'] ?? 'frase'}' == tipo).toList();
      if (delTipo.isNotEmpty) frases = delTipo;
    }
    if (frases.isEmpty) return null;
    final ultima = '${await dato('frase_ultima') ?? ''}';
    final nuevas = frases.where((f) => '${f['texto']}'.trim() != ultima).toList();
    if (nuevas.isNotEmpty) frases = nuevas;
    final f = frases[(azar ?? math.Random()).nextInt(frases.length)];
    final texto = '${f['texto']}'.trim();
    await base?.escribir('frase_ultima', texto);
    final autor = '${f['autor'] ?? ''}'.trim();
    return (
      texto: texto,
      autor: autor.isEmpty ? 'Anónimo' : autor,
      tipo: tipoFraseSingular['${f['tipo'] ?? 'frase'}'] ?? 'Frase',
    );
  }

  // ---------------------------------------------------------------- vigía de la señal

  Timer? _vigia;

  /// Revisa la señal sola, sin esperar a que el vendedor presione Sincronizar: sin señal (o con algo pendiente
  /// por subir) lo intenta cada [cada]; con señal, sincroniza cuando el último contacto tiene más de [conSenalCada].
  /// Así el indicador regresa a verde en cuanto vuelve la conexión y no cae en rojo mientras hay señal.
  void vigilarSenal({
    Duration cada = const Duration(seconds: 15),
    Duration conSenalCada = const Duration(seconds: 90),
  }) {
    _vigia?.cancel();
    _vigia = Timer.periodic(cada, (_) => revisarSenal(conSenalCada: conSenalCada));
  }

  /// Una revisión del vigía (pública para las pruebas).
  Future<void> revisarSenal({Duration conSenalCada = const Duration(seconds: 90)}) async {
    if (api == null || base == null || _enCurso != null || !emparejado) return;
    final u = _ultimaConexion;
    final toca = u == null || pendientes > 0 || reloj().difference(u) >= conSenalCada;
    if (toca) await sincronizar();
  }

  @override
  void dispose() {
    _vigia?.cancel();
    _recorrido?.cancel();
    _enVivo?.cancel();
    if (segundoPlano) unawaited(plataforma?.seguimientoEnSegundoPlano(false));
    super.dispose();
  }

  // ---------------------------------------------------------------- sincronización

  /// Latido, subir la cola y bajar lo que cambió. Sin señal no hace nada malo: todo queda para después.
  ///
  /// Si ya hay una sincronización en curso, devuelve esa misma (no se encima otra).
  ///
  /// Con [soloLatido] (la posición en vivo) solo manda el latido, salvo que traiga comandos del supervisor o haya algo
  /// por subir: entonces hace la sincronización completa.
  Future<void> sincronizar({bool completo = false, bool soloLatido = false}) {
    if (api == null || base == null) return Future.value();
    return _enCurso ??= _sincronizar(completo, soloLatido).whenComplete(() => _enCurso = null);
  }

  Future<void>? _enCurso;

  Future<void> _sincronizar(bool completo, [bool soloLatido = false]) async {
    sincronizando = !soloLatido;
    ultimoError = null;
    notifyListeners();
    try {
      final comandos = await _latido();
      if (soloLatido && comandos.isEmpty && !completo && await cola!.contarPendientes() == 0) return;
      await _limpiarCola();
      var resincronizar = completo;
      var borrar = false;
      for (final c in comandos) {
        switch (c['tipo']) {
          case 'resincronizar':
            resincronizar = true;
          case 'borrar':
            borrar = true;
        }
      }
      if (!bloqueado) await _subir();
      if (borrar) {
        await _borrarTodo();
        return;
      }
      if (!bloqueado) {
        await _bajar(resincronizar);
        await _bajarImagenes();
      }
      _estado['ultima_sync'] = horaOdoo(reloj());
    } on SinSenal {
      _ultimaConexion = null;
      ultimoError = 'Sin señal. Lo capturado está guardado en el celular y se enviará después.';
    } on ApiError catch (e) {
      switch (e.codigo) {
        case 'token_invalido':
          noAutorizado = true;
        case 'dispositivo_bloqueado':
          _estado['bloqueado'] = true;
      }
      ultimoError = e.mensaje;
    } finally {
      sincronizando = false;
      if (base != null) {
        pendientes = await cola!.contarPendientes();
        await _guardarEstado();
      }
      notifyListeners();
      // Jornada que se abrió o se cerró en Odoo: el recorrido arranca o se detiene solo.
      if (ubicador != null) unawaited(revisarRecorrido().catchError((_) {}));
    }
  }

  Future<List<Map>> _latido() async {
    final hechos = ((_estado['comandos_hechos'] as List?) ?? const []).cast<Object?>();
    final zona = await zonaCelular();
    final posicion = _posicionParaLatido();
    final r = await api!.latido({
      'app_version': appVersion,
      'cola_pendiente': await cola!.contarPendientes(),
      'ultima_sync': _estado['ultima_sync'],
      'comandos_hechos': hechos,
      'pin_fallas': intentosPin,
      'bateria': ?await _bateria(),
      'zona': ?zona,
      'posicion': ?posicion,
    });
    noAutorizado = false;
    _ultimaConexion = reloj();
    _estado['ultimo_contacto'] = reloj().toUtc().toIso8601String();
    // La señal ya no borra las fallas de PIN: Odoo las recibe y, al máximo, bloquea el celular.
    if (r['pin_fallas_max'] is num) _estado['pin_fallas_max'] = r['pin_fallas_max'];
    _estado
      ..['comandos_hechos'] = <int>[]
      ..['licencia'] = r['licencia']
      ..['version_minima'] = r['version_minima'] ?? '1.0.0'
      ..['actualizacion'] = r['actualizacion']
      ..['bloqueado'] = r['estado'] == 'bloqueado';
    if (r['trabajar_hasta'] is String) _estado['trabajar_hasta'] = r['trabajar_hasta'];
    posicionCada = (r['posicion_cada_s'] as num?)?.toInt() ?? 0;
    if (posicionCada <= 0) detenerEnVivo();
    if (r.containsKey('pin')) {
      // PIN temporal nuevo del supervisor: se puede volver a intentar.
      if ((r['pin'] as Map?)?['hash'] != (_estado['pin'] as Map?)?['hash']) _pinLibre();
      _estado['pin'] = r['pin'];
      if (r['pin'] == null || r['pin'] == false) desbloqueado = true;
    }
    final servidor = r['servidor'] as String?;
    if (servidor != null) {
      // La hora del servidor manda: si el celular iba adelantado, la marca se corrige.
      _estado['hora_maxima'] = servidor;
    }
    final comandos = ((r['comandos'] as List?) ?? const []).whereType<Map>().toList();
    final nuevosHechos = <int>[];
    for (final c in comandos) {
      switch (c['tipo']) {
        case 'bloquear':
          _estado['bloqueado'] = true;
        case 'desbloquear':
          _estado['bloqueado'] = false;
          _pinLibre();
      }
      if (c['id'] is int && c['tipo'] != 'borrar') nuevosHechos.add(c['id'] as int);
    }
    _estado['comandos_hechos'] = nuevosHechos;
    return comandos;
  }

  /// Una vez al día borra del celular lo que Odoo ya recibió hace más de 15 días (con su ticket guardado).
  Future<void> _limpiarCola() async {
    final hoy = reloj().toIso8601String().substring(0, 10);
    if (_estado['limpieza'] == hoy) return;
    _estado['limpieza'] = hoy;
    await cola!.limpiar();
  }

  Future<void> _subir() async {
    // En lotes y en orden; si se cae la señal a medias, lo que falta sigue pendiente.
    for (var vuelta = 0; vuelta < 40; vuelta++) {
      final lote = await cola!.pendientes(limite: 50);
      if (lote.isEmpty) return;
      final resultados = await api!.subir(lote.map((o) => o.paraSubir()).toList());
      await cola!.aplicarResultados(resultados);
      if (resultados.length < lote.length) return;
      // Las que regresaron con error siguen pendientes: no se reintentan en la misma vuelta.
      final siguen = (await cola!.pendientes(limite: 50)).map((o) => o.uuid).toSet();
      if (lote.every((o) => siguen.contains(o.uuid))) return;
    }
  }

  Future<void> _bajar(bool completo) async {
    final marcas = completo
        ? <String, Object?>{}
        : Map<String, Object?>.from(((await base!.leer('marcas')) as Map?)?.cast<String, Object?>() ?? {});
    // Una marca sin su dato guardado (por ejemplo, la versión anterior de la app recibió las frases pero no las
    // guardaba) haría que Odoo no las vuelva a mandar: se pide de nuevo esa parte.
    for (final (marca, parte) in const [
      ('catalogo', 'catalogo'),
      ('precios', 'listas'),
      ('frases', 'frases'),
      ('logo', 'logo'),
    ]) {
      if (marcas.containsKey(marca) && await base!.leer(parte) == null) marcas.remove(marca);
    }
    final r = await api!.bajar(marcas);
    final guardar = <String, Object?>{};
    for (final parte in partesBajada) {
      if (r.containsKey(parte) && r[parte] != null) guardar[parte] = r[parte];
    }
    if (r['sesion'] is Map) {
      final s = (r['sesion'] as Map).cast<String, Object?>();
      _estado['sesion'] = {'usuario': s['usuario'], 'empresa': s['empresa'], 'dispositivo_id': s['dispositivo_id']};
      _estado['pin'] = s['pin'];
    }
    await base!.escribirVarios(guardar);
    await _actualizarMarca();
  }

  // ---------------------------------------------------------------- imágenes

  final _imagenes = <int, Uint8List?>{};

  /// La miniatura si ya está en memoria (para pintar sin parpadeo); `null` si hay que leerla con [imagen].
  (Uint8List?,)? imagenEnMemoria(int productoId) => _imagenes.containsKey(productoId) ? (_imagenes[productoId],) : null;

  /// Miniatura guardada del producto, o null si no tiene (o aún no baja). Funciona sin señal.
  Future<Uint8List?> imagen(int productoId) async {
    if (_imagenes.containsKey(productoId)) return _imagenes[productoId];
    final b64 = await base?.leer('img:$productoId');
    final bytes = b64 is String && b64.isNotEmpty ? base64Decode(b64) : null;
    _imagenes[productoId] = bytes;
    return bytes;
  }

  /// Baja una sola vez las miniaturas nuevas o cambiadas del catálogo. Si falla, sigue sin fotos y reintenta en la
  /// siguiente sincronización.
  Future<void> _bajarImagenes() async {
    final jornadas = ((await base!.leer('jornadas')) as List?)?.whereType<Map>() ?? const <Map>[];
    final activas = jornadas.any((j) => (j['config'] as Map?)?['imagenes'] == true);
    if (!activas) return;
    final catalogo = ((await base!.leer('catalogo')) as List?)?.whereType<Map>() ?? const <Map>[];
    final versiones = ((await base!.leer('img_versiones')) as Map?)?.cast<String, Object?>() ?? <String, Object?>{};
    final faltan = <int>[];
    for (final p in catalogo) {
      final id = p['id'];
      final version = '${p['imagen'] ?? ''}';
      if (id is! int) continue;
      // La variante que usa la foto de su producto no la baja: la baja el producto que la representa.
      final de = p['imagen_id'];
      if (de is int && de != id) continue;
      if (version.isEmpty) {
        if (versiones.remove('$id') != null) {
          await base!.borrarDato('img:$id');
          _imagenes.remove(id);
        }
      } else if (versiones['$id'] != version) {
        faltan.add(id);
      }
    }
    try {
      // Hasta 1,200 por sincronización (30 llamadas); lo que falte baja en la siguiente.
      for (var i = 0; i < faltan.length && i < 1200; i += 40) {
        final lote = faltan.sublist(i, i + 40 > faltan.length ? faltan.length : i + 40);
        final r = await api!.imagenes(lote);
        final guardar = <String, Object?>{};
        for (final id in lote) {
          final img = r['$id'];
          if (img is Map && img['b64'] is String) {
            guardar['img:$id'] = img['b64'];
            versiones['$id'] = img['version'] ?? '';
          } else {
            versiones['$id'] = catalogo.firstWhere((p) => p['id'] == id)['imagen'];
          }
          _imagenes.remove(id);
        }
        guardar['img_versiones'] = versiones;
        await base!.escribirVarios(guardar);
        notifyListeners();
      }
    } on SinSenal {
      return;
    } on ApiError {
      return;
    }
  }

  /// Comando "borrar" del supervisor: ya intentó subir lo pendiente; borra la base, el token y la llave.
  Future<void> _borrarTodo() async {
    await base?.close();
    base = null;
    cola = null;
    await borrarBase?.call();
    final instalacion = await almacen.leer(Claves.idInstalacion);
    await almacen.borrarTodo();
    if (instalacion != null) await almacen.escribir(Claves.idInstalacion, instalacion);
    api = null;
    _estado = {};
    desbloqueado = false;
    pendientes = 0;
    marcaEmpresa.value = const Marca();
  }
}
