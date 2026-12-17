import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../../../core/errors/app_failure.dart';

class EncryptedBlobResult {
  const EncryptedBlobResult({
    required this.encryptedBlob,
    required this.keyBase64,
    required this.sha256Hex,
  });

  final Uint8List encryptedBlob;
  final String keyBase64;
  final String sha256Hex;
}

/// Client-side AES-256-GCM + SHA-256 file encryption using `package:cryptography`
/// (WebCrypto-accelerated on Web, pure Dart / native-safe on Android).
/// Packed format: [12-byte nonce][ciphertext][16-byte GCM authentication tag].
class AttachmentCryptoService {
  AttachmentCryptoService();

  static const int nonceLength = 12;
  static const int macLength = 16;

  final AesGcm _aesGcm = AesGcm.with256bits();
  final Sha256 _sha256 = Sha256();

  Future<EncryptedBlobResult> encryptBytes(Uint8List plaintext) async {
    final secretKey = await _aesGcm.newSecretKey();
    final keyBytes = await secretKey.extractBytes();
    final nonce = _aesGcm.newNonce();

    final secretBox = await _aesGcm.encrypt(
      plaintext,
      secretKey: secretKey,
      nonce: nonce,
    );

    final packed = Uint8List(
      nonce.length + secretBox.cipherText.length + secretBox.mac.bytes.length,
    );
    packed.setRange(0, nonce.length, nonce);
    packed.setRange(
      nonce.length,
      nonce.length + secretBox.cipherText.length,
      secretBox.cipherText,
    );
    packed.setRange(
      nonce.length + secretBox.cipherText.length,
      packed.length,
      secretBox.mac.bytes,
    );

    final digest = await _sha256.hash(packed);
    return EncryptedBlobResult(
      encryptedBlob: packed,
      keyBase64: base64Encode(keyBytes),
      sha256Hex: _toHex(digest.bytes),
    );
  }

  Future<Uint8List> decryptBytes({
    required Uint8List encryptedBlob,
    required String keyBase64,
    required String expectedSha256Hex,
  }) async {
    if (encryptedBlob.length < nonceLength + macLength) {
      throw const AppFailure('Encrypted attachment is corrupted or truncated.');
    }

    final digest = await _sha256.hash(encryptedBlob);
    final actualHex = _toHex(digest.bytes);
    if (actualHex != expectedSha256Hex.toLowerCase()) {
      throw const AppFailure(
        'Encrypted attachment SHA-256 integrity check failed.',
      );
    }

    final nonce = encryptedBlob.sublist(0, nonceLength);
    final cipherEnd = encryptedBlob.length - macLength;
    final cipherText = encryptedBlob.sublist(nonceLength, cipherEnd);
    final macBytes = encryptedBlob.sublist(cipherEnd);

    final secretKey = SecretKey(base64Decode(keyBase64));
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );

    try {
      final clear = await _aesGcm.decrypt(secretBox, secretKey: secretKey);
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      throw const AppFailure(
        'Attachment decryption failed: invalid key or authentication tag.',
      );
    }
  }

  static String _toHex(List<int> bytes) {
    final sb = StringBuffer();
    for (final b in bytes) {
      sb.write(b.toRadixString(16).padLeft(2, '0'));
    }
    return sb.toString();
  }
}
