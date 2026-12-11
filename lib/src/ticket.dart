import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/services.dart';

import 'api.dart';

/// Tipo de ticket que pide `POST /ticket` según la operación de la cola (el cobro al vender es un cobro).
const tiposConTicket = {'pedido': 'pedido', 'cobro': 'cobro', 'anticipo': 'cobro', 'devolucion': 'devolucion'};

/// Nombre para el vendedor.
const nombreTipoTicket = {'pedido': 'Pedido', 'cobro': 'Cobro', 'anticipo': 'Cobro al vender', 'devolucion': 'Devolución'};

/// El ticket que arma Odoo: renglones listos para la impresora térmica (32 caracteres en 58 mm, 48 en 80 mm) y,
/// si se pidió, el PDF para compartir.
class Ticket {
  const Ticket({
    required this.nombre,
    required this.texto,
    this.ancho = 32,
    this.papelMm = 58,
    this.pdf,
    this.provisional = false,
  });

  final String nombre;
  final List<String> texto;
  final int ancho;
  final int papelMm;
  final Uint8List? pdf;

  /// Armado en el celular sin señal (sin folio de Odoo).
  final bool provisional;

  static Ticket desdeJson(Map json) => Ticket(
    nombre: '${json['nombre'] ?? 'ticket.pdf'}',
    texto: [for (final r in (json['texto'] as List?) ?? const []) '$r'],
    ancho: (json['ancho'] as num?)?.toInt() ?? 32,
    papelMm: (json['papel_mm'] as num?)?.toInt() ?? 58,
    pdf: json['pdf'] is String && (json['pdf'] as String).isNotEmpty ? base64Decode(json['pdf'] as String) : null,
  );

  /// Lo que se guarda en el celular para reimprimir sin señal (sin el PDF, que pesa).
  Map<String, Object?> paraGuardar() => {'nombre': nombre, 'texto': texto, 'ancho': ancho, 'papel_mm': papelMm};
}

/// Impresora Bluetooth ya vinculada en el celular.
class Impresora {
  const Impresora(this.nombre, this.direccion);

  final String nombre;
  final String direccion;

  static Impresora? desdeJson(Object? json) {
    if (json is! Map || json['direccion'] is! String) return null;
    return Impresora('${json['nombre'] ?? json['direccion']}', json['direccion'] as String);
  }

  Map<String, Object?> aJson() => {'nombre': nombre, 'direccion': direccion};
}

// Página de códigos PC850 (ESC t 2): la que traen casi todas las impresoras térmicas portátiles.
const _pc850 = {
  'Ç': 0x80, 'ü': 0x81, 'é': 0x82, 'â': 0x83, 'ä': 0x84, 'à': 0x85, 'ç': 0x87, 'ê': 0x88, 'ë': 0x89, 'è': 0x8A,
  'ï': 0x8B, 'î': 0x8C, 'ì': 0x8D, 'Ä': 0x8E, 'É': 0x90, 'ô': 0x93, 'ö': 0x94, 'ò': 0x95, 'û': 0x96, 'ù': 0x97,
  'Ö': 0x99, 'Ü': 0x9A, '×': 0x9E, 'á': 0xA0, 'í': 0xA1, 'ó': 0xA2, 'ú': 0xA3, 'ñ': 0xA4, 'Ñ': 0xA5, 'ª': 0xA6,
  'º': 0xA7, '¿': 0xA8, '½': 0xAB, '¡': 0xAD, 'Á': 0xB5, 'Â': 0xB6, 'À': 0xB7, 'Í': 0xD6, 'Ó': 0xE0, 'Ú': 0xE9,
  '°': 0xF8, '·': 0xFA,
};

const _sinAcento = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ä': 'a', 'Á': 'A', 'À': 'A', 'Â': 'A', 'Ä': 'A', 'é': 'e', 'è': 'e', 'ê': 'e',
  'ë': 'e', 'É': 'E', 'È': 'E', 'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', 'Í': 'I', 'ó': 'o', 'ò': 'o', 'ô': 'o',
  'ö': 'o', 'Ó': 'O', 'Ö': 'O', 'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', 'Ú': 'U', 'Ü': 'U', 'ñ': 'n', 'Ñ': 'N',
  'ç': 'c', 'Ç': 'C', '¿': '?', '¡': '!', '°': 'o', 'º': 'o', 'ª': 'a', '×': 'x', '·': '.', '½': '1/2',
  '–': '-', '—': '-', '‘': "'", '’': "'", '“': '"', '”': '"', '…': '...', '€': 'EUR',
};

/// Un renglón en bytes para la impresora: ASCII tal cual; acentos y ñ en PC850 o, si la impresora no los muestra
/// bien, sin acento. Lo que no se puede imprimir sale como "?".
List<int> _bytesRenglon(String renglon, bool acentos) {
  final salida = <int>[];
  for (final u in renglon.runes) {
    final letra = String.fromCharCode(u);
    if (u >= 0x20 && u < 0x7F) {
      salida.add(u);
    } else if (acentos && _pc850.containsKey(letra)) {
      salida.add(_pc850[letra]!);
    } else if (_sinAcento.containsKey(letra)) {
      salida.addAll(ascii.encode(_sinAcento[letra]!));
    } else if (u == 0x09) {
      salida.add(0x20);
    } else {
      salida.add(0x3F);
    }
  }
  return salida;
}

/// Los bytes ESC/POS del ticket: inicia la impresora, elige PC850, un renglón por línea, avanza el papel y corta
/// (las portátiles sin cuchilla ignoran el corte).
Uint8List escPos(List<String> texto, {bool acentos = true, int ancho = 0}) {
  final b = BytesBuilder()
    ..add(const [0x1B, 0x40]) // ESC @: inicia
    ..add(const [0x1B, 0x74, 0x02]); // ESC t 2: PC850
  for (final renglon in texto) {
    final r = ancho > 0 && renglon.length > ancho ? renglon.substring(0, ancho) : renglon;
    b
      ..add(_bytesRenglon(r.replaceAll(RegExp(r'[\r\n]'), ' '), acentos))
      ..addByte(0x0A);
  }
  b
    ..add(const [0x1B, 0x64, 0x04]) // ESC d 4: avanza 4 renglones
    ..add(const [0x1D, 0x56, 0x42, 0x00]); // GS V B 0: corte parcial
  return b.toBytes();
}

/// Lo que la app pide a Android: zona horaria, impresoras Bluetooth, imprimir y compartir el PDF.
abstract class Plataforma {
  /// Zona horaria del celular (IANA, por ejemplo `America/Tijuana`), o null si no se pudo leer.
  Future<String?> zona();

  /// Impresoras Bluetooth vinculadas en el celular. Lanza [ApiError] si falta el permiso o el Bluetooth está apagado.
  Future<List<Impresora>> impresoras();

  Future<void> imprimir(String direccion, Uint8List bytes);

  /// Comparte el PDF; con [whatsapp] lo abre directo en WhatsApp si está instalado.
  Future<void> compartirPdf(String nombre, Uint8List pdf, {bool whatsapp = true});

  /// Comparte texto (el ticket provisional sin señal), directo en WhatsApp si está instalado.
  Future<void> compartirTexto(String texto, {bool whatsapp = true});

  /// Nivel de la batería de 0 a 1, o null si no se pudo leer.
  Future<double?> bateria();

  /// Prende o apaga el aviso fijo que deja seguir la jornada con la app en segundo plano. Devuelve si quedó prendido.
  Future<bool> seguimientoEnSegundoPlano(bool prender);
}

class PlataformaAndroid implements Plataforma {
  const PlataformaAndroid();

  static const _canal = MethodChannel('lat.odai.ruta/ticket');

  Future<T?> _llamar<T>(String metodo, [Map<String, Object?>? args]) async {
    try {
      return await _canal.invokeMethod<T>(metodo, args);
    } on PlatformException catch (e) {
      throw ApiError(e.code, e.message ?? 'No se pudo completar.');
    } on MissingPluginException {
      throw ApiError('datos', 'Este celular no lo permite.');
    }
  }

  @override
  Future<String?> zona() async {
    try {
      final z = await _llamar<String>('zona');
      return z == null || z.isEmpty ? null : z;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<Impresora>> impresoras() async {
    final lista = await _llamar<List<Object?>>('impresoras') ?? const [];
    return lista.map(Impresora.desdeJson).whereType<Impresora>().toList();
  }

  @override
  Future<void> imprimir(String direccion, Uint8List bytes) =>
      _llamar<String>('imprimir', {'direccion': direccion, 'bytes': bytes});

  @override
  Future<void> compartirPdf(String nombre, Uint8List pdf, {bool whatsapp = true}) =>
      _llamar<String>('compartir', {'nombre': nombre, 'pdf': pdf, 'whatsapp': whatsapp});

  @override
  Future<void> compartirTexto(String texto, {bool whatsapp = true}) =>
      _llamar<String>('compartir_texto', {'texto': texto, 'whatsapp': whatsapp});

  @override
  Future<double?> bateria() async {
    try {
      final b = await _llamar<double>('bateria');
      return b == null || b < 0 ? null : b;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<bool> seguimientoEnSegundoPlano(bool prender) async {
    try {
      return await _llamar<bool>('segundo_plano', {'prender': prender}) ?? false;
    } catch (_) {
      return false;
    }
  }
}
