import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/login_screen.dart';
import 'screens/pos_screen.dart';

class DesktopScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.trackpad,
        PointerDeviceKind.stylus,
      };
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final serverUrl = prefs.getString('server_url') ?? 'https://atayatoko.aty0.com';
  final token = prefs.getString('auth_token') ?? '';
  final email = prefs.getString('user_email') ?? '';
  final role = prefs.getString('user_role') ?? 'cashier';

  runApp(AtayaTokoKasirApp(
    initialServerUrl: serverUrl,
    initialToken: token,
    initialEmail: email,
    initialRole: role,
  ));
}

class AtayaTokoKasirApp extends StatelessWidget {
  final String initialServerUrl;
  final String initialToken;
  final String initialEmail;
  final String initialRole;

  const AtayaTokoKasirApp({
    super.key,
    required this.initialServerUrl,
    required this.initialToken,
    required this.initialEmail,
    required this.initialRole,
  });

  @override
  Widget build(BuildContext context) {
    final hasSession = initialToken.isNotEmpty && initialEmail.isNotEmpty;
    return MaterialApp(
      title: 'ATAYATOKO Kasir',
      debugShowCheckedModeBanner: false,
      scrollBehavior: DesktopScrollBehavior(),
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF059669),
        scaffoldBackgroundColor: const Color(0xFFF1F5F9),
      ),
      home: hasSession
          ? PosScreen(
              serverUrl: initialServerUrl,
              token: initialToken,
              userEmail: initialEmail,
              userRole: initialRole,
            )
          : LoginScreen(initialServerUrl: initialServerUrl),
    );
  }
}
