import 'package:flutter_test/flutter_test.dart';
import 'package:simanja/services/strip_markdown.dart';

void main() {
  test('membuang penanda Markdown', () {
    expect(stripMarkdown('Buka **SIMANJA** lalu tekan **"+"**.'),
        'Buka SIMANJA lalu tekan "+".');
    expect(stripMarkdown('# Judul\n* satu\n- dua\n*miring* `kode`'),
        'Judul\n• satu\n• dua\nmiring kode');
    expect(stripMarkdown('2 * 3 = 6'), '2 * 3 = 6');
  });
}
