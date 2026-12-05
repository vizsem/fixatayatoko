import 'package:atayatoko_kasir/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('Render halaman login AtayaTokoKasirApp', (WidgetTester tester) async {
    await tester.pumpWidget(
      const AtayaTokoKasirApp(
        initialServerUrl: 'https://atayatoko.aty0.com',
        initialToken: '',
        initialEmail: '',
        initialRole: 'cashier',
      ),
    );
    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('ATAYATOKO Kasir'), findsOneWidget);
  });
}

