import 'dart:math';
import 'dart:typed_data';

/// Active face model identifier stored with every template.
///
/// Bump this whenever preprocessing or alignment changes: templates from an
/// older pipeline are ignored at load time and the student must re-enrol.
const faceEmbeddingModelVersion = 'opencv-sface-2021dec-128-fp32-align2';

/// Converts an embedding into little-endian float32 bytes for SQLite storage.
///
/// Embeddings are normalized before matching, not before encryption; preserving
/// the model output here keeps re-enrollment and sync byte-stable.
List<int> encodeFaceEmbedding(List<double> embedding) {
  final data = ByteData(embedding.length * 4);
  for (var index = 0; index < embedding.length; index++) {
    data.setFloat32(index * 4, embedding[index], Endian.little);
  }
  return data.buffer.asUint8List();
}

/// Decodes little-endian float32 template bytes from SQLite.
List<double> decodeFaceEmbedding(List<int> bytes) {
  if (bytes.isEmpty || bytes.length % 4 != 0) {
    throw const FormatException('Face embedding has an invalid byte length.');
  }
  final data = ByteData.sublistView(Uint8List.fromList(bytes));
  return List<double>.generate(
    bytes.length ~/ 4,
    (index) => data.getFloat32(index * 4, Endian.little),
    growable: false,
  );
}

/// Normalizes an embedding to unit length so cosine similarity is a dot product.
List<double> normalizeFaceEmbedding(List<double> embedding) {
  if (embedding.isEmpty) {
    throw ArgumentError.value(embedding, 'embedding', 'must not be empty');
  }
  var sumOfSquares = 0.0;
  for (final value in embedding) {
    sumOfSquares += value * value;
  }
  if (!sumOfSquares.isFinite || sumOfSquares <= 1e-12) {
    throw ArgumentError('Face embedding cannot be normalized.');
  }
  final norm = sqrt(sumOfSquares);
  return List<double>.generate(
    embedding.length,
    (index) => embedding[index] / norm,
    growable: false,
  );
}

/// Best-effort in-place zeroing for embeddings released from memory.
void zeroFaceEmbedding(List<double> embedding) {
  for (var index = 0; index < embedding.length; index++) {
    embedding[index] = 0;
  }
}

/// One decrypted, normalized template while Pass Mode is active.
class StudentFaceTemplate {
  final String id;
  final String studentId;
  final String modelVersion;
  final List<double> embedding;
  final DateTime createdAt;

  const StudentFaceTemplate({
    required this.id,
    required this.studentId,
    required this.modelVersion,
    required this.embedding,
    required this.createdAt,
  });
}

/// Bulk template load used at session start.
class FaceTemplateLoadResult {
  final List<StudentFaceTemplate> templates;
  final int unreadableCount;

  const FaceTemplateLoadResult({
    required this.templates,
    required this.unreadableCount,
  });

  static const empty = FaceTemplateLoadResult(
    templates: [],
    unreadableCount: 0,
  );
}

/// Stated session budget for decrypted templates on a 300-student roster.
///
/// The raw payload is 300 templates x 128 float64 values = 300 KiB. The
/// remaining headroom covers Dart object headers, map entries, strings and
/// allocator fragmentation. Temporary buffers used while decrypting are freed
/// before the next template is loaded and are outside this budget.
///
/// This is a host/device memory target, not an accuracy or latency budget.
const faceTemplateCacheMemoryBudgetBytes = 1024 * 1024;

/// Estimated retained bytes for [templateCount] decrypted 128-d templates.
///
/// [perTemplateOverheadBytes] is a conservative allowance for the
/// [StudentFaceTemplate] object, its strings and the cache map entry.
int estimateFaceTemplateCacheBytes(
  int templateCount, {
  int dimensions = 128,
  int perTemplateOverheadBytes = 512,
}) {
  if (templateCount < 0 || dimensions <= 0 || perTemplateOverheadBytes < 0) {
    throw ArgumentError('Template counts and dimensions must be positive.');
  }
  return templateCount * (dimensions * 8 + perTemplateOverheadBytes);
}

/// Session-scoped decrypted templates.
///
/// The cache is intentionally owned by the session notifier and cleared when
/// Pass Mode unlocks, the session ends, or the provider is disposed. It never
/// writes templates to disk and never retains a camera frame.
class FaceTemplateCache {
  final Map<String, StudentFaceTemplate> _byStudent = {};

  int get length => _byStudent.length;

  bool get isEmpty => _byStudent.isEmpty;

  bool contains(String studentId) => _byStudent.containsKey(studentId);

  List<StudentFaceTemplate> get all =>
      List<StudentFaceTemplate>.unmodifiable(_byStudent.values);

  StudentFaceTemplate? templateFor(String studentId) => _byStudent[studentId];

  void replaceAll(Iterable<StudentFaceTemplate> templates) {
    clear();
    for (final template in templates) {
      _byStudent[template.studentId] = template;
    }
  }

  /// Replaces one student's template after on-the-spot enrollment.
  void replaceStudent(String studentId, StudentFaceTemplate? template) {
    removeStudent(studentId);
    if (template != null && template.studentId == studentId) {
      _byStudent[studentId] = template;
    }
  }

  void removeStudent(String studentId) {
    final removed = _byStudent.remove(studentId);
    if (removed != null) {
      zeroFaceEmbedding(removed.embedding);
    }
  }

  /// Drops references and zeroes the embedding buffers.
  void clear() {
    for (final template in _byStudent.values) {
      zeroFaceEmbedding(template.embedding);
    }
    _byStudent.clear();
  }
}
