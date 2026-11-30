import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

abstract interface class FaceTemplateKeyStorage {
  Future<String?> readKey();
  Future<void> writeKey(String value);
}

class FlutterSecureFaceTemplateKeyStorage implements FaceTemplateKeyStorage {
  static const _keyName = 'lectureguard_face_template_aes_key';

  final FlutterSecureStorage _storage;

  const FlutterSecureFaceTemplateKeyStorage({
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) : _storage = storage;

  @override
  Future<String?> readKey() => _storage.read(key: _keyName);

  @override
  Future<void> writeKey(String value) =>
      _storage.write(key: _keyName, value: value);
}

class EncryptedFaceEmbedding {
  final Uint8List ciphertext;
  final Uint8List nonce;
  final Uint8List mac;

  const EncryptedFaceEmbedding({
    required this.ciphertext,
    required this.nonce,
    required this.mac,
  });
}

class FaceTemplateEncryptionService {
  final FaceTemplateKeyStorage _keyStorage;
  final AesGcm _cipher = AesGcm.with256bits();
  Future<SecretKey>? _keyFuture;

  FaceTemplateEncryptionService({
    FaceTemplateKeyStorage? keyStorage,
  }) : _keyStorage = keyStorage ?? const FlutterSecureFaceTemplateKeyStorage();

  Future<EncryptedFaceEmbedding> encrypt(List<int> embedding) async {
    final secretBox = await _cipher.encrypt(
      embedding,
      secretKey: await _getKey(createIfMissing: true),
    );
    return EncryptedFaceEmbedding(
      ciphertext: Uint8List.fromList(secretBox.cipherText),
      nonce: Uint8List.fromList(secretBox.nonce),
      mac: Uint8List.fromList(secretBox.mac.bytes),
    );
  }

  Future<Uint8List> decrypt(EncryptedFaceEmbedding embedding) async {
    final plaintext = await _cipher.decrypt(
      SecretBox(
        embedding.ciphertext,
        nonce: embedding.nonce,
        mac: Mac(embedding.mac),
      ),
      secretKey: await _getKey(createIfMissing: false),
    );
    return Uint8List.fromList(plaintext);
  }

  Future<SecretKey> _getKey({required bool createIfMissing}) {
    return _keyFuture ??= _readOrCreateKey(createIfMissing: createIfMissing)
        .catchError((Object error) {
      _keyFuture = null;
      throw error;
    });
  }

  Future<SecretKey> _readOrCreateKey({required bool createIfMissing}) async {
    var encodedKey = await _keyStorage.readKey();
    if (encodedKey == null) {
      if (!createIfMissing) {
        throw StateError('The face-template encryption key is missing.');
      }
      final keyBytes =
          List<int>.generate(32, (_) => Random.secure().nextInt(256));
      encodedKey = base64UrlEncode(keyBytes);
      await _keyStorage.writeKey(encodedKey);
    }

    final keyBytes = base64Url.decode(encodedKey);
    if (keyBytes.length != 32) {
      throw StateError('The face-template encryption key is invalid.');
    }
    return SecretKey(keyBytes);
  }
}
