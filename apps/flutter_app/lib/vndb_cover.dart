import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

typedef VndbCover = ({String id, String title, Uri image, Uri thumbnail});

final _idPattern = RegExp(r'^v[1-9][0-9]{0,18}$');
final _endpoint = Uri.https('api.vndb.org', '/kana/vn');

Uri? _imageUri(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  return uri != null &&
          uri.scheme == 'https' &&
          (uri.host == 's.vndb.org' || uri.host == 't.vndb.org') &&
          uri.port == 443 &&
          uri.userInfo.isEmpty &&
          !uri.hasFragment &&
          uri.path.length > 1
      ? uri
      : null;
}

List<VndbCover> parseVndbCovers(Object? response) {
  if (response case {'results': final List<Object?> results}) {
    final seen = <String>{};
    return [
      for (final result in results)
        if (result case {
          'id': final String id,
          'image': final Map image,
        } when _idPattern.hasMatch(id))
          if (_imageUri(image['url']) case final Uri url when seen.add(id))
            (
              id: id,
              title: switch (result) {
                {'alttitle': final String title} when title.trim().isNotEmpty =>
                  title,
                {'title': final String title} when title.trim().isNotEmpty =>
                  title,
                _ => id,
              },
              image: url,
              thumbnail: _imageUri(image['thumbnail']) ?? url,
            ),
    ];
  }
  throw const FormatException('Invalid VNDB search response');
}

class VndbCoverClient {
  final _http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..maxConnectionsPerHost = 4;

  void close() => _http.close(force: true);

  Future<List<VndbCover>> search(String query) async {
    final title = query.trim();
    if (title.isEmpty) return [];
    final id = title.toLowerCase();
    final byId = _idPattern.hasMatch(id);
    final payload = jsonEncode({
      'filters': byId ? ['id', '=', id] : ['search', '=', title],
      'fields': 'title,alttitle,image.url,image.thumbnail',
      if (!byId) 'sort': 'searchrank',
      'results': 20,
    });
    final bytes = await _request(_endpoint, 1024 * 1024, payload: payload);
    return parseVndbCovers(jsonDecode(utf8.decode(bytes)));
  }

  Future<Uint8List> image(Uri uri, {bool thumbnail = false}) {
    if (_imageUri(uri.toString()) == null) {
      throw const FormatException('Unexpected VNDB image URL');
    }
    return _request(uri, (thumbnail ? 4 : 16) * 1024 * 1024);
  }

  Future<Uint8List> _request(Uri uri, int limit, {String? payload}) {
    HttpClientRequest? request;
    Future<Uint8List> receive() async {
      final connection = await _http.openUrl(
        payload == null ? 'GET' : 'POST',
        uri,
      );
      request = connection;
      connection.followRedirects = false;
      if (payload != null) {
        connection.headers.contentType = ContentType.json;
        connection.write(payload);
      }
      final response = await connection.close();
      if (response.statusCode != HttpStatus.ok ||
          response.contentLength > limit) {
        await response.listen(null).cancel();
        throw HttpException(
          'Unexpected VNDB response: ${response.statusCode}',
          uri: uri,
        );
      }
      final bytes = BytesBuilder(copy: false);
      await for (final chunk in response) {
        if (bytes.length + chunk.length > limit) {
          throw const FormatException('VNDB response exceeds the size limit');
        }
        bytes.add(chunk);
      }
      return bytes.takeBytes();
    }

    return receive().timeout(
      const Duration(seconds: 25),
      onTimeout: () {
        request?.abort();
        throw TimeoutException('The VNDB request timed out');
      },
    );
  }
}
