/// Membuang penanda Markdown ringan agar tidak tampil sebagai simbol mentah.
String stripMarkdown(String t) => t
    .replaceAllMapped(RegExp(r'(\*\*|__)(.+?)\1', dotAll: true), (m) => m[2]!)
    .replaceAllMapped(RegExp(r'(?<![\*\w])\*(?!\s)([^*\n]+?)\*(?!\*)'), (m) => m[1]!)
    .replaceAllMapped(RegExp(r'`([^`\n]+)`'), (m) => m[1]!)
    .replaceAll(RegExp(r'^#{1,6}\s+', multiLine: true), '')
    .replaceAllMapped(
      RegExp(r'^(\s*)[*+-]\s+', multiLine: true),
      (m) => '${m[1]}• ',
    );
