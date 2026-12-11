import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter/services.dart';

import 'api.dart';
import 'motor.dart';

const _canal = MethodChannel('lat.odai.ruta/actualizar');

/// Descarga el APK de la versión nueva desde Odoo y abre el instalador de Android. Devuelve "ok" si se abrió el
/// instalador, o "permiso" si Android primero pidió permitir instalar apps de esta fuente (hay que volver a tocar
/// Actualizar después de permitirlo).
Future<String> actualizarApp(Motor motor, {void Function(double? avance)? avance}) async {
  final version = motor.actualizacion;
  final api = motor.api;
  if (version == null || api == null) throw ApiError('datos', 'No hay actualización pendiente.');
  final carpeta = await _canal.invokeMethod<String>('carpeta');
  if (carpeta == null) throw ApiError('datos', 'No se pudo preparar la descarga.');
  final archivo = File('$carpeta/odai-ruta-${version['version']}.apk');
  if (!await archivo.exists() || await archivo.length() == 0) {
    final parcial = File('${archivo.path}.parcial');
    await api.descargar('apk', {'id': version['id']}, parcial,
        avance: (recibidos, total) => avance?.call(total == null || total == 0 ? null : recibidos / total));
    await parcial.rename(archivo.path);
  }
  // Odoo manda la huella del APK: si lo descargado no coincide (descarga dañada o alterada), no se instala.
  final esperada = '${version['sha256'] ?? ''}'.toLowerCase();
  if (esperada.isNotEmpty) {
    final huella = (await sha256.bind(archivo.openRead()).first).toString();
    if (huella != esperada) {
      await archivo.delete();
      throw ApiError('datos', 'La actualización no se descargó bien. Intente de nuevo con buena señal.');
    }
  }
  return await _canal.invokeMethod<String>('instalar', {'ruta': archivo.path}) ?? 'ok';
}

/// Abre [url] en el navegador del celular. Devuelve false si no se pudo.
Future<bool> abrirEnNavegador(String url) async {
  try {
    await _canal.invokeMethod<String>('abrir', {'url': url});
    return true;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
