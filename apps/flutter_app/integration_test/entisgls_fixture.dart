import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _clickThrough =
    '<command><basic_flag hit_transparency="true"/></command>';

const _buttonStyle = '''
<declare_style><style id="fixture-button"><mask rect="true"/></style></declare_style>
''';

Future<void> writeEntisGlsFixture(Directory game) async {
  await File('${game.path}/entis-launcher.xml').writeAsString(r'''
<?xml version="1.0" encoding="utf-8"?>
<script>
  <archive path="story.noa"/>
  <file path="$(CURRENT)"/>
  <display caption="Aether EntisGLS preview fixture" width="320" height="180"/>
</script>
''');
  await _writeNoa(game, 'story.noa', 'main.srcxml', '''
<?xml version="1.0" encoding="utf-8"?>
<xscript><code>
  <bg src="white"/><msg text="最初の行"/>
  <bg src="black"/><msg text="Saved fixture line"/>
  <bg src="white"/><msg text="After the saved line"/>
</code></xscript>
''');
  await _writeNoa(game, 'title-source.noa', 'system.inf', '''
<?xml version="1.0" encoding="utf-8"?>
<skin>$_buttonStyle
<page id="ID_TITLE_PAGE" width="320" height="180">
  <rectangle width="320" height="180" color="0xffd04020">$_clickThrough</rectangle>
  <button id="ID_START" style="fixture-button" x="16" y="128" width="96" height="36"/>
  <button id="ID_LOAD" style="fixture-button" x="208" y="128" width="96" height="36"/>
</page></skin>
''');
  await File('${game.path}/aether.lua').writeAsString('''
assert(aether.engine == 'entisgls')
aether.add_file('wm_title.noa', aether.read_file('title-source.noa'))
''');
  await _writeNoa(game, 'wm_window.noa', 'system.inf', '''
<?xml version="1.0" encoding="utf-8"?>
<skin>$_buttonStyle
  <page id="ID_MESSAGE_WINDOW" width="320" height="180">
    <static_text id="ID_MESSAGE" x="32" y="32" width="256" height="44">
      <style><font face="Default" size="24"/><text color="0x20a0e0"/></style>
    </static_text>
    <button id="ID_SAVE" style="fixture-button" x="208" y="128" width="96" height="36"/>
  </page>
  <page id="ID_MESSAGE_NAME_WINDOW" width="320" height="180"/>
  <page id="ID_SAVE_PAGE" width="320" height="180">
    <rectangle width="320" height="180" color="0xff3050c0">$_clickThrough</rectangle>
    <button id="ID_SAVE_0" style="fixture-button" x="112" y="68" width="96" height="44"/>
  </page>
  <page id="ID_LOAD_PAGE" width="320" height="180">
    <rectangle width="320" height="180" color="0xff30a0c0">$_clickThrough</rectangle>
    <button id="ID_SAVE_0" style="fixture-button" x="112" y="68" width="96" height="44"/>
  </page>
  <page id="ID_MSGBOX_LOAD" width="320" height="180">
    <rectangle x="104" y="60" width="112" height="60" color="0xffe0a020">$_clickThrough</rectangle>
    <button id="ID_YES" style="fixture-button" x="112" y="68" width="96" height="44"/>
  </page>
</skin>
''');
}

// The fixture uses a single UTF-8 named, uncompressed member in each NOA.
Future<void> _writeNoa(
  Directory game,
  String archive,
  String member,
  String xml,
) async {
  final contents = utf8.encode(xml);
  final name = [...utf8.encode(member), 0];
  final indexSize = 44 + name.length;
  final bytes = ByteData(96 + indexSize + contents.length);
  final output = bytes.buffer.asUint8List();
  void text(int offset, List<int> value) => output.setAll(offset, value);
  void u32(int offset, int value) =>
      bytes.setUint32(offset, value, Endian.little);
  void u64(int offset, int value) =>
      bytes.setUint64(offset, value, Endian.little);
  text(0, [69, 110, 116, 105, 115, 26]);
  u32(8, 0x02000400);
  text(64, ascii.encode('DirEntry'));
  u64(72, indexSize);
  u32(80, 1);
  u64(84, contents.length);
  u32(92, 0x01000000);
  u64(100, 16 + indexSize);
  u32(120, name.length);
  text(124, name);
  text(80 + indexSize, ascii.encode('filedata'));
  u64(88 + indexSize, contents.length);
  text(96 + indexSize, contents);
  await File('${game.path}/$archive').writeAsBytes(output);
}
