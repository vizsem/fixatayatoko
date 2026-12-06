import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'screens/login_screen.dart';
import 'screens/home_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AdminRakApp());
}

class AdminRakApp extends StatelessWidget {
  const AdminRakApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'ATAYATOKO Admin Rak',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF0F766E),
        scaffoldBackgroundColor: const Color(0xFFF8FAFC),
        appBarTheme: const AppBarTheme(
          backgroundColor: Color(0xFF0F172A),
          foregroundColor: Colors.white,
          elevation: 0,
        ),
      ),
      home: const _BootstrapGate(),
    );
  }
}

class _BootstrapGate extends StatefulWidget {
  const _BootstrapGate();

  @override
  State<_BootstrapGate> createState() => _BootstrapGateState();
}

class _BootstrapGateState extends State<_BootstrapGate> {
  Future<({String baseUrl, String token, String email, String role})?>? _sessionFuture;

  @override
  void initState() {
    super.initState();
    _sessionFuture = _loadSession();
  }

  Future<({String baseUrl, String token, String email, String role})?> _loadSession() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('rak_token') ?? '';
    final baseUrl = prefs.getString('rak_base_url') ?? 'https://atayatoko.aty0.com';
    final email = prefs.getString('rak_email') ?? '';
    final role = prefs.getString('rak_role') ?? 'staff';
    if (token.isEmpty) return null;
    return (baseUrl: baseUrl, token: token, email: email, role: role);
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: _sessionFuture,
      builder: (context, snap) {
        if (snap.connectionState != ConnectionState.done) {
          return const Scaffold(body: Center(child: CircularProgressIndicator()));
        }
        final session = snap.data;
        if (session == null) return const LoginScreen();
        return HomeScreen(
          baseUrl: session.baseUrl,
          token: session.token,
          userEmail: session.email,
          userRole: session.role,
        );
      },
    );
  }
}

