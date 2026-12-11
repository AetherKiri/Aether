import 'dart:convert';
import 'dart:io';

const archiveFixturePassword = 'test password';

Future<File> writeOnsArchive(
  Directory scratch, {
  bool encrypted = false,
}) => File(
  '${scratch.path}/${scratch.uri.pathSegments.where((part) => part.isNotEmpty).last}.zip',
).writeAsBytes(base64Decode(encrypted ? _encryptedOnsZip : _onsZip));

// Stored ZIP with Archive ONS/0.txt containing an asset-free ONS script.
const _onsZip =
    'UEsDBBQAAAAAAAAAIQAXwrnvGAAAABgAAAARAAAAQXJjaGl2ZSBPTlMvMC50eHQq'
    'ZGVmaW5lCmdhbWUKKnN0YXJ0CmVuZApQSwECFAMUAAAAAAAAACEAF8K57xgAAAAY'
    'AAAAEQAAAAAAAAAAAAAAgAEAAAAAQXJjaGl2ZSBPTlMvMC50eHRQSwUGAAAAAAEA'
    'AQA/AAAARwAAAAAA';

// Same ONS script in a password-protected ZIP.
const _encryptedOnsZip =
    'UEsDBAoACQAAAABAISgXwrnvJAAAABgAAAATAAAARW5jcnlwdGVkIE9OUy8wLnR4'
    'dI38+So5MDzaaViLjFkrIWs73SAULYrYlOmaokHr3eSB3vJ7h1BLBwgXwrnvJAAA'
    'ABgAAABQSwECHgMKAAkAAAAAQCEoF8K57yQAAAAYAAAAEwAAAAAAAAAAAAAApIEA'
    'AAAARW5jcnlwdGVkIE9OUy8wLnR4dFBLBQYAAAAAAQABAEEAAABlAAAAAAA=';
