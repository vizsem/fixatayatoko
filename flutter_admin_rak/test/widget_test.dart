import 'package:flutter_test/flutter_test.dart';
import 'package:atayatoko_admin_rak/main.dart';

void main() {
  testWidgets('AdminRakApp smoke test', (WidgetTester tester) async {
    await tester.pumpWidget(const AdminRakApp());
    expect(find.byType(AdminRakApp), findsOneWidget);
  });
}

