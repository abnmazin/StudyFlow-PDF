import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:isar/isar.dart';

import '../models/isar_models.dart';
import '../models/university_file.dart';
import '../models/university_folder.dart';
import 'file_manager_service.dart';

/// The university library's offline copy: what this device last saw of the
/// folders and files, and what it still owes the cloud.
///
/// Isar is the read layer and Firestore is the sync layer. Nothing in here
/// touches the network — [syncFoldersAndFiles] lives on `UniversityService`,
/// which owns the Firestore queries, and [flushPending] takes the sender as an
/// argument. That split is what makes this class testable without Firebase and
/// without Isar being shared with anything else, and it is why a rule like "a
/// queued position collapses into the newest one for that file" can be asserted
/// in a plain widget test.
///
/// The university id is passed per call rather than held, because the same
/// device can be logged into two universities in turn and a cache row is only
/// ever asked about the university it was fetched for.
class UniversityCacheService {
  UniversityCacheService({FileManagerService? fileManager, Isar? isar})
    : _fileManager = fileManager ?? FileManagerService(),
      _injectedIsar = isar;

  final FileManagerService _fileManager;

  /// An Isar handed in by a test, or null in the app.
  ///
  /// This is the seam that lets the queue rules be asserted in a plain test: the
  /// production path reaches the database through `FileManagerService`, whose
  /// `init()` needs a documents directory and the whole app boot, and a test that
  /// has to boot the app to check that two positions collapse into one row is a
  /// test nobody writes.
  final Isar? _injectedIsar;

  Isar get _isar => _injectedIsar ?? _fileManager.isar;

  // ===========================================================================
  // WRITES — what came down from Firestore
  // ===========================================================================

  /// Stores the folders a sync fetched, keeping each row's [CachedUniversityFolder.lastSyncedAt]
  /// at the moment of the write.
  ///
  /// Folders the server has soft-deleted are stored with `isDeleted` rather than
  /// dropped: the row has to keep existing so a file inside it can still be
  /// resolved, and the listing filters on the flag exactly as the Firestore query
  /// did.
  Future<void> upsertFolders(
    List<UniversityFolder> folders, {
    required String universityId,
    DateTime? syncedAt,
  }) async {
    if (folders.isEmpty) return;
    final now = syncedAt ?? DateTime.now();
    final rows = folders
        .map(
          (f) => CachedUniversityFolder()
            ..folderId = f.id
            ..universityId = f.universityId.isEmpty ? universityId : f.universityId
            ..name = f.name
            ..createdBy = f.createdBy
            ..sortOrder = f.sortOrder
            ..isDeleted = f.isDeleted
            ..createdAt = f.createdAt
            ..lastSyncedAt = now,
        )
        .toList();

    await _isar.writeTxn(() async {
      await _isar.cachedUniversityFolders.putAll(rows);
    });
  }

  /// Stores the files a sync fetched. See [upsertFolders] for why soft-deleted
  /// rows are kept.
  Future<void> upsertFiles(
    List<UniversityFile> files, {
    required String universityId,
    DateTime? syncedAt,
  }) async {
    if (files.isEmpty) return;
    final now = syncedAt ?? DateTime.now();
    final rows = files
        .map(
          (f) => CachedUniversityFile()
            ..fileId = f.id
            ..fileHash = f.fileHash
            ..folderId = f.folderId
            ..universityId = f.universityId.isEmpty ? universityId : f.universityId
            ..name = f.name
            ..storagePath = f.storagePath
            ..mimeType = f.mimeType
            ..uploadedBy = f.uploadedBy
            ..syncCode = f.syncCode
            ..sizeBytes = f.sizeBytes
            ..totalPages = f.totalPages
            ..sortOrder = f.sortOrder
            ..isDeleted = f.isDeleted
            ..uploadedAt = f.uploadedAt
            ..lastSyncedAt = now,
        )
        .toList();

    await _isar.writeTxn(() async {
      await _isar.cachedUniversityFiles.putAll(rows);
    });
  }

  /// Removes every cached folder and file for one university.
  ///
  /// This is a deletion, deliberately: the only caller is the kicked-account
  /// path, where the rows are another person's university and a machine in a lab
  /// or a shared office is exactly where that matters. It deletes folders and
  /// files and nothing else — the pending queue holds the user's own reading
  /// positions, and losing those over a logout would be a worse bug than the one
  /// this prevents.
  Future<void> clearForUniversity(String universityId) async {
    if (universityId.isEmpty) return;
    await _isar.writeTxn(() async {
      await _isar.cachedUniversityFolders
          .filter()
          .universityIdEqualTo(universityId)
          .deleteAll();
      await _isar.cachedUniversityFiles
          .filter()
          .universityIdEqualTo(universityId)
          .deleteAll();
    });
  }

  // ===========================================================================
  // READS — Isar only, no network, ever
  // ===========================================================================

  /// The library's folders, newest sort order first, as the Firestore query
  /// ordered them. Soft-deleted folders are excluded here so every caller gets
  /// the same list it would have got from the server.
  Future<List<UniversityFolder>> getFolders(String universityId) async {
    if (universityId.isEmpty) return const [];
    final rows = await _isar.cachedUniversityFolders
        .filter()
        .universityIdEqualTo(universityId)
        .isDeletedEqualTo(false)
        .sortBySortOrder()
        .findAll();
    return rows.map(_toFolder).toList();
  }

  /// Every cached folder including the soft-deleted ones.
  ///
  /// The deletion path needs this and the listing does not: a folder is retired
  /// by flagging the cached row, and a flag can only be set on a row that the
  /// filtered read would refuse to return.
  Future<List<UniversityFolder>> getFoldersIncludingDeleted(
    String universityId,
  ) async {
    if (universityId.isEmpty) return const [];
    final rows = await _isar.cachedUniversityFolders
        .filter()
        .universityIdEqualTo(universityId)
        .sortBySortOrder()
        .findAll();
    return rows.map(_toFolder).toList();
  }

  /// Live version of [getFolders]. The library screen listens to this instead of
  /// a Firestore snapshot, which is the whole point: a write that lands in Isar —
  /// from a sync, or from an admin's own action — reaches the screen either way,
  /// and with no connection the screen still has a list to draw.
  Stream<List<UniversityFolder>> watchFolders(String universityId) {
    if (universityId.isEmpty) return const Stream.empty();
    return _isar.cachedUniversityFolders
        .filter()
        .universityIdEqualTo(universityId)
        .isDeletedEqualTo(false)
        .sortBySortOrder()
        .watch(fireImmediately: true)
        .map(
          (rows) =>
              rows.map(_toFolder).toList(growable: false),
        );
  }

  /// One folder's files in the order the listing draws them.
  Future<List<UniversityFile>> getFiles(
    String universityId,
    String folderId,
  ) async {
    if (universityId.isEmpty || folderId.isEmpty) return const [];
    final rows = await _isar.cachedUniversityFiles
        .filter()
        .universityIdEqualTo(universityId)
        .folderIdEqualTo(folderId)
        .isDeletedEqualTo(false)
        .findAll();
    return _orderFiles(rows.map(_toFile).toList());
  }

  /// Live version of [getFiles].
  ///
  /// University id first, as the two arguments are: they are the pair a filter
  /// needs, and keeping them in the order the caller already holds them — the
  /// university, then the folder it is opening — is what stopped this being
  /// called backwards.
  Stream<List<UniversityFile>> watchFilesInFolder(
    String universityId,
    String folderId,
  ) {
    if (universityId.isEmpty || folderId.isEmpty) {
      return const Stream.empty();
    }
    return _isar.cachedUniversityFiles
        .filter()
        .universityIdEqualTo(universityId)
        .folderIdEqualTo(folderId)
        .isDeletedEqualTo(false)
        .watch(fireImmediately: true)
        .map((rows) => _orderFiles(rows.map(_toFile).toList()));
  }

  /// The cached row for a content hash, or null.
  ///
  /// This is the lookup the viewer needs when a document opens: the hash is the
  /// cross-device identity, so it is the only thing the local library and the
  /// cloud library can be matched on.
  Future<UniversityFile?> findFileByHash(String fileHash) async {
    if (fileHash.isEmpty) return null;
    final row = await _isar.cachedUniversityFiles
        .filter()
        .fileHashEqualTo(fileHash)
        .isDeletedEqualTo(false)
        .findFirst();
    return row == null ? null : _toFile(row);
  }

  /// When this device last fetched the library, or null if it never has.
  ///
  /// The library screen uses this to be honest about what it is showing: a list
  /// with a date on it is a cache, and a list without one is a first launch that
  /// has not reached the server yet.
  Future<DateTime?> lastSyncedAt(String universityId) async {
    if (universityId.isEmpty) return null;
    final folder = await _isar.cachedUniversityFolders
        .filter()
        .universityIdEqualTo(universityId)
        .lastSyncedAtIsNotNull()
        .sortByLastSyncedAtDesc()
        .findFirst();
    return folder?.lastSyncedAt;
  }

  // ===========================================================================
  // THE QUEUE — what this device owes the cloud
  // ===========================================================================

  /// Queues one write that could not go up. Returns the stored row.
  ///
  /// [payloadJson] must be the same field map a direct send would have written,
  /// because [flushPending] hands it straight to the sender.
  Future<PendingSyncItem> queuePending({
    required String type,
    required String fileHash,
    required Map<String, dynamic> payload,
  }) async {
    final item = PendingSyncItem()
      ..queueKey = '$type:$fileHash'
      ..type = type
      ..fileHash = fileHash
      ..payloadJson = jsonEncode(payload)
      ..createdAt = DateTime.now()
      ..retryCount = 0;

    await _isar.writeTxn(() async {
      // `queueKey` is unique with `replace`, so this is an overwrite of the
      // previous row for the same (type, file) rather than a second one. That is
      // deliberate: the cloud document is last-write-wins, so the queue must not
      // keep positions the reader has already scrolled past.
      await _isar.pendingSyncItems.put(item);
    });
    return item;
  }

  /// The queued writes, oldest first.
  Future<List<PendingSyncItem>> pendingItems() {
    return _isar.pendingSyncItems.where().sortByCreatedAt().findAll();
  }

  /// How many writes are waiting. Cheap enough for a status line.
  Future<int> pendingCount() => _isar.pendingSyncItems.count();

  /// Sends every queued write through [send] and drops the ones that went up.
  ///
  /// [send] returns true when the write landed. A failure increments
  /// `retryCount` and leaves the row queued — the position is still the reader's
  /// real one and must go up later, so dropping it would lose the read position
  /// they actually stopped at. Returns the number of items sent.
  ///
  /// The whole queue is attempted even after one failure: a position on file A
  /// is unrelated to file B, and stopping at the first error would let one
  /// unreachable file hold every other write hostage.
  Future<int> flushPending(
    Future<bool> Function(PendingSyncItem item) send,
  ) async {
    final items = await pendingItems();
    var sent = 0;
    for (final item in items) {
      bool ok;
      try {
        ok = await send(item);
      } catch (e) {
        debugPrint(
          '☁️ [UniversityCacheService] queued ${item.type} for '
          '${_shortHash(item.fileHash)} threw: $e',
        );
        ok = false;
      }
      if (ok) {
        sent++;
        await _isar.writeTxn(() async {
          await _isar.pendingSyncItems.delete(item.id);
        });
      } else {
        item.retryCount++;
        await _isar.writeTxn(() async {
          await _isar.pendingSyncItems.put(item);
        });
      }
    }
    return sent;
  }

  // ===========================================================================
  // SHAPE CONVERSION — the only place a cached row becomes a screen model
  // ===========================================================================

  UniversityFolder _toFolder(CachedUniversityFolder row) => UniversityFolder(
    id: row.folderId,
    universityId: row.universityId,
    name: row.name,
    createdBy: row.createdBy,
    createdAt: row.createdAt,
    isDeleted: row.isDeleted,
    sortOrder: row.sortOrder,
  );

  UniversityFile _toFile(CachedUniversityFile row) => UniversityFile(
    id: row.fileId,
    universityId: row.universityId,
    folderId: row.folderId,
    name: row.name,
    fileHash: row.fileHash,
    storagePath: row.storagePath,
    sizeBytes: row.sizeBytes,
    mimeType: row.mimeType,
    uploadedBy: row.uploadedBy,
    uploadedAt: row.uploadedAt,
    totalPages: row.totalPages,
    isDeleted: row.isDeleted,
    syncCode: row.syncCode,
    sortOrder: row.sortOrder,
  );

  /// Manual order first, then upload time, which is the same rule the Firestore
  /// listing used. Kept here rather than imported so the cache and the server
  /// answer "in what order" the same way even if one of them is edited.
  static List<UniversityFile> _orderFiles(List<UniversityFile> files) {
    files.sort((a, b) {
      final byOrder = a.sortOrder.compareTo(b.sortOrder);
      if (byOrder != 0) return byOrder;
      return a.uploadedAt.compareTo(b.uploadedAt);
    });
    return files;
  }

  static String _shortHash(String hash) =>
      hash.length <= 12 ? hash : '${hash.substring(0, 12)}...';
}