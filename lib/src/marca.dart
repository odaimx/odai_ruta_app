import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

/// Marca que ve el vendedor: la de la empresa de su Odoo (nombre y logo). La app no lleva marca propia: antes de
/// emparejar, o si la empresa no tiene logo, se muestra un ícono genérico.
@immutable
class Marca {
  const Marca({this.nombre = '', this.logo});

  final String nombre;
  final Uint8List? logo;
}

/// La marca actual; la actualiza el motor al abrir, al emparejar y en cada bajada.
final marcaEmpresa = ValueNotifier<Marca>(const Marca());

/// Bytes del logo guardado (base64), o null si no hay o no se puede leer.
Uint8List? logoDesdeBase64(Object? b64) {
  if (b64 is! String || b64.isEmpty) return null;
  try {
    return base64Decode(b64);
  } on FormatException {
    return null;
  }
}
