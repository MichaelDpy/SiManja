import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/screens/analytics_page.dart';

void main() {
  test('interval sumbu = 1/2/5 × 10^n', () {
    expect(niceAxisInterval(1560000), 2000000);
    expect(niceAxisInterval(1), 1);
    expect(niceAxisInterval(3500), 5000);
  });
}
