import 'package:isar/isar.dart';
import 'package:uuid/uuid.dart';

part 'isar_models.g.dart';

// ─────────────────────────────────────────────────────────────────────────────
// ClassFolder: Organises PDFs into user-created subject groups
// ─────────────────────────────────────────────────────────────────────────────

@collection
class ClassFolder {
  Id id = Isar.autoIncrement;

  @Index()
  String uuid = '';

  @Index()
  String name = '';

  String? icon;
  int? color;

  @Index()
  int orderIndex = 0;

  List<String> pdfIds = [];

  String? lastActivePdfId;

  /// Use this factory to create new instances with auto-generated UUIDs.
  static ClassFolder create({
    String? uuid,
    required String name,
    String? icon,
    int? color,
    int orderIndex = 0,
    List<String>? pdfIds,
  }) {
    return ClassFolder()
      ..uuid = uuid ?? const Uuid().v4()
      ..name = name
      ..icon = icon
      ..color = color
      ..orderIndex = orderIndex
      ..pdfIds = pdfIds ?? [];
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PdfDocument: Tracks every imported PDF and its working copy
// ─────────────────────────────────────────────────────────────────────────────

@collection
class PdfDocument {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  String uuid = '';

  @Index()
  String originalPath = '';

  @Index()
  String? originalDisplayName;

  @Index()
  String? fileHash;

  String? workingPath;
  DateTime? workingCreatedAt;
  DateTime? workingModifiedAt;

  DateTime? lastOpenedAt;
  int lastPage = 1;
  double lastZoom = 1.0;
  double lastScroll = 0.0;

  int totalPages = 0;
  int fileSize = 0;

  @Index()
  String? classId;

  int annotationCount = 0;
  int commentCount = 0;

  List<String> tags = [];
  bool isPinned = false;

  bool isEditing = false;
  bool hasUnsavedChanges = false;

  String? thumbnailPath;

  DateTime createdAt = DateTime.now();

  static PdfDocument create({
    String? uuid,
    required String originalPath,
    String? originalDisplayName,
    String? workingPath,
    DateTime? workingCreatedAt,
    DateTime? workingModifiedAt,
    DateTime? lastOpenedAt,
    int lastPage = 1,
    double lastZoom = 1.0,
    double lastScroll = 0.0,
    int totalPages = 0,
    int fileSize = 0,
    String? classId,
    int annotationCount = 0,
    int commentCount = 0,
    List<String>? tags,
    bool isPinned = false,
    bool isEditing = false,
    bool hasUnsavedChanges = false,
    String? thumbnailPath,
    DateTime? createdAt,
    String? fileHash,
  }) {
    return PdfDocument()
      ..uuid = uuid ?? const Uuid().v4()
      ..originalPath = originalPath
      ..originalDisplayName = originalDisplayName
      ..fileHash = fileHash
      ..workingPath = workingPath
      ..workingCreatedAt = workingCreatedAt
      ..workingModifiedAt = workingModifiedAt
      ..lastOpenedAt = lastOpenedAt
      ..lastPage = lastPage
      ..lastZoom = lastZoom
      ..lastScroll = lastScroll
      ..totalPages = totalPages
      ..fileSize = fileSize
      ..classId = classId
      ..annotationCount = annotationCount
      ..commentCount = commentCount
      ..tags = tags ?? []
      ..isPinned = isPinned
      ..isEditing = isEditing
      ..hasUnsavedChanges = hasUnsavedChanges
      ..thumbnailPath = thumbnailPath
      ..createdAt = createdAt ?? DateTime.now();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// PdfSnapshot: Point-in-time copy of a working PDF (history / undo layer)
// ─────────────────────────────────────────────────────────────────────────────

@collection
class PdfSnapshot {
  Id id = Isar.autoIncrement;

  String uuid = '';

  @Index()
  String pdfId = '';

  String filePath = '';
  int version = 1;
  String? description;

  int annotationCount = 0;
  int commentCount = 0;

  DateTime createdAt = DateTime.now();
  String? createdBy;

  static PdfSnapshot create({
    String? uuid,
    required String pdfId,
    required String filePath,
    required int version,
    String? description,
    int annotationCount = 0,
    int commentCount = 0,
    DateTime? createdAt,
    String? createdBy = 'user',
  }) {
    return PdfSnapshot()
      ..uuid = uuid ?? const Uuid().v4()
      ..pdfId = pdfId
      ..filePath = filePath
      ..version = version
      ..description = description
      ..annotationCount = annotationCount
      ..commentCount = commentCount
      ..createdAt = createdAt ?? DateTime.now()
      ..createdBy = createdBy;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// TrashItem: Soft-deleted PDFs held for 30 days before permanent removal
// ─────────────────────────────────────────────────────────────────────────────

@collection
class TrashItem {
  Id id = Isar.autoIncrement;

  String uuid = '';

  @Index()
  String originalPdfId = '';

  String name = '';
  String filePath = '';
  int fileSize = 0;

  @Index()
  DateTime deletedAt = DateTime.now();

  @Index()
  DateTime expiresAt = DateTime.now();

  String? originalClassId;
  String? originalDataJson;

  bool canRestore = true;

  static TrashItem create({
    String? uuid,
    required String originalPdfId,
    required String name,
    required String filePath,
    int fileSize = 0,
    DateTime? deletedAt,
    DateTime? expiresAt,
    String? originalClassId,
    String? originalDataJson,
    bool canRestore = true,
  }) {
    final now = DateTime.now();
    return TrashItem()
      ..uuid = uuid ?? const Uuid().v4()
      ..originalPdfId = originalPdfId
      ..name = name
      ..filePath = filePath
      ..fileSize = fileSize
      ..deletedAt = deletedAt ?? now
      ..expiresAt = expiresAt ?? now.add(const Duration(days: 30))
      ..originalClassId = originalClassId
      ..originalDataJson = originalDataJson
      ..canRestore = canRestore;
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// StudyTask: Daily to-do items persisted via Isar
// ─────────────────────────────────────────────────────────────────────────────

@embedded
class IsarPoint {
  double? dx;
  double? dy;
}

@embedded
class IsarRect {
  double? left;
  double? top;
  double? right;
  double? bottom;
}

@collection
class IsarHighlight {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  String uuid = ''; // Matches Highlight.id

  @Index()
  String pdfUuid = ''; // Links to PdfDocument.uuid

  List<IsarPoint> path = [];
  int color = 0;
  int page = 1;
  double strokeWidth = 5.0;
  String type = ''; // HighlightType enum name
  List<IsarRect>? rects;
  int? backgroundColor;
  bool isSynced = false;
  int updatedAt = 0;
}

@collection
class IsarComment {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  String uuid = ''; // Matches PdfComment.id

  @Index()
  String pdfUuid = ''; // Links to PdfDocument.uuid

  String createdBy = '';

  int page = 1;
  IsarPoint? position;
  String content = '';
  String attachedMediaUrl = '';
  double? mediaHeight;
  DateTime date = DateTime.now();
  int color = 0;
  double fontSize = 14.0;
  bool isBold = false;
  bool isLatex = false;
  String fontFamily = 'Times New Roman';
  bool showBorder = true;
  int borderColor = 0;
  int bgColor = 0;
  bool isSynced = false;
  int updatedAt = 0;
}

@collection
class IsarBookmark {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  String uuid = ''; // Matches PdfBookmark.id

  @Index()
  String pdfUuid = ''; // Links to PdfDocument.uuid

  int page = 1;
  String name = '';
}

// ─────────────────────────────────────────────────────────────────────────────
// DeletedAnnotation: Stores soft-deleted items as JSON snapshots for auditing/restoration
// ─────────────────────────────────────────────────────────────────────────────

@collection
class DeletedAnnotation {
  Id id = Isar.autoIncrement;

  @Index()
  late String originalId; // The ID of the comment/highlight

  @Index()
  late String pdfId;

  late String itemType; // 'comment', 'highlight', 'drawing', 'math'
  late int pageNumber;
  late String deletedBy; // Username who deleted it
  late DateTime deletedAt;
  late String
  contentSnapshot; // The full JSON representation of the deleted item
  bool isSynced = false;

  Map<String, dynamic> toJson() {
    return {
      'originalId': originalId,
      'pdfId': pdfId,
      'itemType': itemType,
      'pageNumber': pageNumber,
      'deletedBy': deletedBy,
      'deletedAt': deletedAt.millisecondsSinceEpoch,
      'contentSnapshot': contentSnapshot,
    };
  }

  static DeletedAnnotation fromJson(Map<String, dynamic> json) {
    return DeletedAnnotation()
      ..originalId = json['originalId'] ?? ''
      ..pdfId = json['pdfId'] ?? ''
      ..itemType = json['itemType'] ?? ''
      ..pageNumber = json['pageNumber'] ?? 0
      ..deletedBy = json['deletedBy'] ?? ''
      ..deletedAt = DateTime.fromMillisecondsSinceEpoch(json['deletedAt'] ?? 0)
      ..contentSnapshot = json['contentSnapshot'] ?? ''
      ..isSynced = true;
  }
}

@collection
class StudyTask {
  Id id = Isar.autoIncrement;

  @Index(unique: true)
  String uuid = '';

  @Index()
  String title = '';

  bool isDone = false;

  DateTime createdAt = DateTime.now();

  static StudyTask create({
    String? uuid,
    required String title,
    bool isDone = false,
    DateTime? createdAt,
  }) {
    return StudyTask()
      ..uuid = uuid ?? const Uuid().v4()
      ..title = title
      ..isDone = isDone
      ..createdAt = createdAt ?? DateTime.now();
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// ReadingDay: one aggregated row per local calendar day
// ─────────────────────────────────────────────────────────────────────────────

/// Daily reading totals, the only reading-history the app keeps.
///
/// The viewer itself stores a *position* per document (`lastPage`,
/// `lastOpenedAt`), never a history, so nothing in the existing data can answer
/// "how much did I read today". This row is the missing aggregate: the viewer
/// session reports elapsed reading seconds and forward page advances, and the
/// dashboard derives today's total, the period average, the streak and the
/// focus points from these rows.
///
/// One row per day keyed by the local calendar date, so a midnight rollover
/// starts a fresh row and the streak can walk backwards day by day.
@collection
class ReadingDay {
  Id id = Isar.autoIncrement;

  /// Local calendar day as `yyyy-MM-dd`. Unique with `replace`, so writing the
  /// same day twice updates that row instead of throwing.
  @Index(unique: true, replace: true)
  String dateKey = '';

  /// Seconds of focused reading accumulated on this day. Only counted while
  /// the document is open *and* the user interacted recently, so a file left
  /// open overnight does not bill a whole night.
  int focusSeconds = 0;

  /// Pages advanced while reading, counted forward only: a jump from page 4
  /// to 40 adds 36. Backwards and repeated page visits add nothing, which keeps
  /// the number an approximation of pages covered rather than pages turned.
  int pagesAdvanced = 0;

  DateTime updatedAt = DateTime.now();
}

// ─────────────────────────────────────────────────────────────────────────────
// University library cache: the folders and files as this device last saw them
// ─────────────────────────────────────────────────────────────────────────────
//
// The university library lives in Firestore and its bytes in Supabase, so with
// no connection there was nothing to read at all: the library screen listened to
// a Firestore stream, the stream errored, and the reader saw an error instead of
// their own library. These two collections are the offline copy — Isar is the
// read layer, Firestore is the sync layer.
//
// Two rules this pair has to keep:
//   * Every field of the Firestore document is mirrored, not the handful the
//     listing draws. A folder rebuilt without `createdBy` or a file without
//     `syncCode` is a folder that cannot be edited and a file the viewer cannot
//     auto-link to a session, and neither failure is visible on the screen that
//     cached it.
//   * The cache is written from the same objects the screen reads, never rebuilt
//     field by field at the call site, so the two shapes cannot drift apart.

/// One `university_folders/{folderId}` document, as of [lastSyncedAt].
@collection
class CachedUniversityFolder {
  Id id = Isar.autoIncrement;

  /// The Firestore document id. Unique with `replace`, so a sync writes the same
  /// row twice without the second write throwing.
  @Index(unique: true, replace: true)
  String folderId = '';

  String universityId = '';
  String name = '';
  String createdBy = '';
  int sortOrder = 0;
  bool isDeleted = false;
  DateTime createdAt = DateTime.now();

  /// When this row last came from Firestore. Null until the first successful
  /// sync, which is how the library screen tells "cached" from "fresh" and why a
  /// number shown on it can be trusted.
  DateTime? lastSyncedAt;
}

/// One `university_files/{fileId}` document, as of [lastSyncedAt].
@collection
class CachedUniversityFile {
  Id id = Isar.autoIncrement;

  /// The Firestore document id, unique with `replace` for the same reason the
  /// folder's is.
  @Index(unique: true, replace: true)
  String fileId = '';

  /// Indexed rather than only carried, because this is how the local library is
  /// matched to a cloud file when a document opens: the cross-device identity is
  /// the content hash, never a local id.
  @Index()
  String fileHash = '';

  /// Indexed because every read of the file list asks for one folder's files.
  @Index()
  String folderId = '';

  String universityId = '';
  String name = '';
  String storagePath = '';
  String mimeType = 'application/pdf';
  String uploadedBy = '';
  String? syncCode;
  int sizeBytes = 0;
  int? totalPages;
  int sortOrder = 0;
  bool isDeleted = false;
  DateTime uploadedAt = DateTime.now();

  DateTime? lastSyncedAt;
}

// ─────────────────────────────────────────────────────────────────────────────
// PendingSyncItem: what this device owes the cloud
// ─────────────────────────────────────────────────────────────────────────────
//
// The one write the app used to drop on the floor: reading position was pushed
// with `unawaited`, so scrolling a library booklet offline ended in a Firestore
// error nobody read and a position that never left the device.
//
// This is a queue of *state*, not of events. The cloud document is
// `university_file_progress/{fileHash}_{userId}` and it is last-write-wins, so a
// queue that kept every page ever read offline would grow without bound and push
// the reader's real position several pages behind. [queueKey] is therefore unique
// with `replace`: queueing a second position for a file overwrites the first, and
// what eventually goes up is where the reader actually stopped.
//
// Annotations are deliberately not here. They sync through the existing
// whole-list reconcile in `performBidirectionalSync`, which hands the complete
// local list to `SyncService.syncExistingAnnotations` and stamps each item
// `isSynced` — the local list is already the queue, and a second one would write
/// every note twice.

@collection
class PendingSyncItem {
  Id id = Isar.autoIncrement;

  /// `type:fileHash`, unique with `replace`. See above: one row per (kind, file),
  /// holding the latest value, is what a last-write-wins document needs.
  @Index(unique: true, replace: true)
  String queueKey = '';

  /// 'progress' today. A string rather than an Isar enum because Isar stores
  /// enums as ints, and the number that means 'progress' would then be a
  /// collection's business rather than something readable in the database file.
  String type = '';

  @Index()
  String fileHash = '';

  /// The Firestore fields as JSON, so the transport that sends a queued item is
  /// the same code that sends a fresh one and cannot drift from it.
  String payloadJson = '';

  DateTime createdAt = DateTime.now();

  /// How many times a send has been tried and failed. Kept so a permanently
  /// unreachable item can be recognised instead of retried for ever.
  int retryCount = 0;
}
