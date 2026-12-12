import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'src/almacen.dart';
import 'src/base_local.dart';
import 'src/motor.dart';
import 'src/pantallas/actualizar_obligatoria.dart';
import 'src/pantallas/emparejar.dart';
import 'src/pantallas/inicio.dart';
import 'src/pantallas/pin.dart';
import 'src/tema.dart';
import 'src/ticket.dart';
import 'src/ubicacion.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final motor = Motor(
    almacen: AlmacenSeguro(),
    abrirBase: BaseLocal.abrir,
    borrarBase: BaseLocal.borrarArchivo,
    // http:// solo al programar; el APK de entrega exige https://.
    permitirHttp: kDebugMode,
    // Zona horaria, impresora Bluetooth y compartir el ticket por WhatsApp.
    plataforma: const PlataformaAndroid(),
  )..ubicador = UbicadorGps();
  runApp(OdaiRutaApp(motor: motor));
  motor.iniciar().then((_) {
    motor.sincronizar();
    // La señal se revisa sola: el indicador regresa a verde sin presionar Sincronizar.
    motor.vigilarSenal();
  });
}

class OdaiRutaApp extends StatefulWidget {
  const OdaiRutaApp({super.key, required this.motor});

  final Motor motor;

  @override
  State<OdaiRutaApp> createState() => _OdaiRutaAppState();
}

class _OdaiRutaAppState extends State<OdaiRutaApp> with WidgetsBindingObserver {
  DateTime? _enSegundoPlano;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      _enSegundoPlano = DateTime.now();
      // El recorrido solo se graba con la app abierta, salvo que la oficina active el segundo plano.
      widget.motor.alSalirDeLaApp();
    } else if (state == AppLifecycleState.resumed) {
      // Más de 5 minutos fuera de la app: se vuelve a pedir el PIN.
      final desde = _enSegundoPlano;
      if (desde != null && DateTime.now().difference(desde) > const Duration(minutes: 5)) {
        widget.motor.bloquearPantalla();
      }
      widget.motor.sincronizar();
      widget.motor.revisarRecorrido();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Venta en Ruta',
      debugShowCheckedModeBanner: false,
      // Siempre en claro, como la pantalla del vendedor en Odoo: en modo oscuro las letras se veían tenues.
      theme: temaOdai(Brightness.light),
      themeMode: ThemeMode.light,
      home: ListenableBuilder(
        listenable: widget.motor,
        builder: (context, _) {
          final motor = widget.motor;
          if (!motor.listo) {
            return const Scaffold(body: Center(child: CircularProgressIndicator()));
          }
          if (!motor.emparejado) return PantallaEmparejar(motor: motor);
          if (!motor.desbloqueado) return PantallaPin(motor: motor);
          if (motor.pinTemporal) return PantallaNuevoPin(motor: motor, obligatorio: true);
          // Versión obligatoria: no se trabaja hasta actualizar (lo pendiente se envía antes).
          if (motor.debeActualizar) return PantallaActualizarObligatoria(motor: motor);
          return PantallaInicio(motor: motor);
        },
      ),
    );
  }
}
