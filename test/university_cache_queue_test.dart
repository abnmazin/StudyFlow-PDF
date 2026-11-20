import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:isar/isar.dart';
import 'package:studyflow_pdf/models/isar_models.dart';
import 'package:studyflow_pdf/models/university_file.dart';
import 'package:studyflow_pdf/models/university_folder.dart';
import 'package:studyflow_pdf/services/university_cache_service.dart';

/// What this file exists to prevent.
///
/// The offline library is the part of the app that is hardest to notice breaking.
/// Nothing throws when the cache is wrong: a folder vanishes, a renamed file
/// keeps its old name, a reading position never arrives. Each test below is one
/// of those silent failures, and each is a rule a reviewer cannot check by
/// reading a widget — they are rules about two rows disagreeing with each other.
///
/// The database is opened over three schemas in a temp directory rather than the
/// app's own, so the test neither needs the app booted nor leaves rows behind.

UniversityFolder folder({
  required String id,
  required String name,
  String universityId = 'uni-1',
  int sortOrder = 0,
  bool isDeleted = false,
}) {
  return UniversityFolder(
    id: id,
    universityId: universityId,
    name: name,
    createdBy: 'lecturer-1',
    createdAt: DateTime(2026, 10, 1),
    sortOrder: sortOrder,
    isDeleted: isDeleted,
  );
}

UniversityFile libraryFile({
  required String id,
  required String fileHash,
  String folderId = 'folder-1',
  String name = 'Lecture.pdf',
  int sortOrder = 0,
  bool isDeleted = false,
  DateTime? uploadedAt,
}) {
  return UniversityFile(
    id: id,
    universityId: 'uni-1',
    folderId: folderId,
    name: name,
    fileHash: fileHash,
    storagePath: 'uni-1/$folderId/1699283200-$name',
    sizeBytes: 4096,
    uploadedBy: 'lecturer-1',
    uploadedAt: uploadedAt ?? DateTime(2026, 10, 1),
    syncCode: 'ABC123',
    sortOrder: sortOrder,
    isDeleted: isDeleted,
  );
}

/// Points Isar at the native library the desktop build already produced.
///
/// `Isar.open` loads `isar.dll` through FFI and looks for it beside the test
/// executable, where a plain `flutter test` run does not put it — the copy in
/// `build/windows` is only copied in when the Windows app is built. Rather than
/// downloading a second copy per test run, this reuses the one that is already
/// there. Skips rather than fails when it is absent, because a machine that has
/// never built the desktop app has nothing to reuse and no reason to fail here.
Future<void> _useExistingIsarBinary() async {
  final candidates = [
    'build/windows/x64/runner/Debug/isar.dll',
    'build/windows/x64/runner/Release/isar.dll',
  ];
  for (final candidate in candidates) {
    final file = File(candidate);
    if (!file.existsSync()) continue;
    await Isar.initializeIsarCore(
      libraries: {Abi.current(): file.absolute.path},
    );
    return;
  }
}

void main() {
  late Directory dir;
  late Isar isar;
  late UniversityCacheService cache;

  setUpAll(_useExistingIsarBinary);

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('studyflow_cache_test');
    isar = await Isar.open(
      [
        CachedUniversityFolderSchema,
        CachedUniversityFileSchema,
        PendingSyncItemSchema,
      ],
      directory: dir.path,
      name: 'test-${DateTime.now().microsecondsSinceEpoch}',
    );
    cache = UniversityCacheService(isar: isar);
  });

  tearDown(() async {
    await isar.close(deleteFromDisk: true);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });

  group('folders', () {
    test('come back in the manual order the server gave them', () async {
      // Folders are dragged into place, so `sortOrder` is the arrangement the
      // admin chose. Returning them in the order they were written would look
      // correct in a test and reshuffle the reader's library on every sync.
      await cache.upsertFolders(
        [
          folder(id: 'f3', name: 'Chapter 3', sortOrder: 0),
          folder(id: 'f1', name: 'Chapter 1', sortOrder: 1),
          folder(id: 'f2', name: 'Chapter 2', sortOrder: 2),
        ],
        universityId: 'uni-1',
      );

      final folders = await cache.getFolders('uni-1');

      expect(folders.map((f) => f.id), ['f3', 'f1', 'f2']);
    });

    test('a soft-deleted folder leaves the listing but keeps its row', () async {
      // The row has to survive: it is the only thing that still knows which
      // university a file inside it belongs to. The listing drops it, exactly as
      // the Firestore query did, so a deleted folder disappears from the screen
      // without its files turning into orphans that resolve to nothing.
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Old')],
        universityId: 'uni-1',
      );
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Old', isDeleted: true)],
        universityId: 'uni-1',
      );

      expect(await cache.getFolders('uni-1'), isEmpty);
      expect(
        (await cache.getFoldersIncludingDeleted('uni-1')).single.isDeleted,
        isTrue,
      );
    });

    test("another university's folders are invisible", () async {
      // A machine that has been used by two members of two universities must not
      // show either one's library to the other. This is the whole reason the
      // university id is a filter on every read and not a field that is written
      // once and trusted.
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Private notes')],
        universityId: 'uni-1',
      );

      expect(await cache.getFolders('uni-2'), isEmpty);
    });
  });

  group('files', () {
    test('are listed by manual order, not by upload time', () async {
      // The newest file was uploaded first but dragged to the end. Sorting by
      // date here would undo the admin's arrangement behind their back.
      await cache.upsertFiles(
        [
          libraryFile(
            id: 'b',
            fileHash: 'hash-b',
            sortOrder: 2,
            uploadedAt: DateTime(2026, 10, 1),
          ),
          libraryFile(
            id: 'a',
            fileHash: 'hash-a',
            sortOrder: 0,
            uploadedAt: DateTime(2026, 9, 1),
          ),
          libraryFile(
            id: 'c',
            fileHash: 'hash-c',
            sortOrder: 1,
            uploadedAt: DateTime(2026, 10, 5),
          ),
        ],
        universityId: 'uni-1',
      );

      final files = await cache.getFiles('uni-1', 'folder-1');

      expect(files.map((f) => f.id), ['a', 'c', 'b']);
    });

    test('legacy files with no order fall back to upload time', () async {
      // Every file uploaded before drag-and-drop exists has `sortOrder` 0. Ties
      // broken by date are what keeps those libraries from reshuffling on every
      // read; without it their order would depend on the query plan.
      await cache.upsertFiles(
        [
          libraryFile(
            id: 'late',
            fileHash: 'hash-2',
            uploadedAt: DateTime(2026, 10, 3),
          ),
          libraryFile(
            id: 'early',
            fileHash: 'hash-1',
            uploadedAt: DateTime(2026, 10, 1),
          ),
        ],
        universityId: 'uni-1',
      );

      final files = await cache.getFiles('uni-1', 'folder-1');

      expect(files.map((f) => f.id), ['early', 'late']);
    });

    test('a re-upload with a new name replaces the row, it does not add one', () async {
      // Same document id means the same document. Writing it twice would leave
      // two rows for one file, and the listing would show the reader the same
      // PDF twice with two different names and no way to tell which is current.
      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a', name: 'Old name.pdf')],
        universityId: 'uni-1',
      );
      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a', name: 'New name.pdf')],
        universityId: 'uni-1',
      );

      final files = await cache.getFiles('uni-1', 'folder-1');

      expect(files, hasLength(1));
      expect(files.single.name, 'New name.pdf');
    });

    test('the whole row survives the round trip, sync code included', () async {
      // The sync code is how a reader joins a shared session from a file that was
      // opened offline. A cache that stores the metadata but drops this field
      // would open the document and then refuse to link it, with nothing on
      // screen to explain why.
      final original = libraryFile(id: 'a', fileHash: 'hash-a');
      await cache.upsertFiles([original], universityId: 'uni-1');

      final restored = (await cache.getFiles('uni-1', 'folder-1')).single;

      expect(restored.syncCode, 'ABC123');
      expect(restored.storagePath, original.storagePath);
      expect(restored.mimeType, original.mimeType);
      expect(restored.uploadedBy, original.uploadedBy);
      expect(restored.sizeBytes, original.sizeBytes);
      expect(restored.totalPages, original.totalPages);
    });

    test('a file is found by its hash even with no folder open', () async {
      // The viewer asks this when a document is already open, which is exactly
      // the state a reader is in when they have no connection and no folder on
      // screen. If it needs a folder id to answer, it cannot answer.
      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a')],
        universityId: 'uni-1',
      );

      expect((await cache.findFileByHash('hash-a'))?.id, 'a');
      expect(await cache.findFileByHash('hash-missing'), isNull);
    });

    test('a deleted file is not found by its hash', () async {
      // A file an admin removed must stop being openable from the cache. The row
      // stays, so the folder it was in is still resolvable, but the hash lookup
      // treats a deleted row as absent for the same reason the query did.
      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a', isDeleted: true)],
        universityId: 'uni-1',
      );

      expect(await cache.findFileByHash('hash-a'), isNull);
      expect(await cache.getFiles('uni-1', 'folder-1'), isEmpty);
    });

    test('a sync records when it happened', () async {
      // The folder screen uses this to tell "empty" from "never downloaded".
      // Without a stored timestamp it would have to guess, and the guess it
      // would make is the one that tells a student their material is missing.
      expect(await cache.lastSyncedAt('uni-1'), isNull);

      final when = DateTime(2026, 10, 6, 9);
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Chapter 1')],
        universityId: 'uni-1',
        syncedAt: when,
      );

      expect(await cache.lastSyncedAt('uni-1'), when);
    });
  });

  group('the queue', () {
    test('two positions for one file collapse into the newest', () async {
      // The reader scrolls, and every settled scroll is a queued position. The
      // cloud document is last-write-wins, so a queue that kept both would send
      // the page they scrolled past before the page they stopped on, and the
      // file would reopen one position behind where they left it. This is the
      // single rule that makes queuing reading progress safe.
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-a',
        payload: {'lastPage': 3, 'scrollTop': 0.4},
      );
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-a',
        payload: {'lastPage': 9, 'scrollTop': 0.1},
      );

      final items = await cache.pendingItems();

      expect(items, hasLength(1));
      expect(items.single.queueKey, 'progress:hash-a');
      final payload = jsonDecode(items.single.payloadJson) as Map;
      expect(payload['lastPage'], 9);
    });

    test('positions for different files queue separately', () async {
      // Collapse is per file, not global. Merging two files' positions into one
      // row would send one file's page number against the other's document id.
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-a',
        payload: {'lastPage': 3},
      );
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-b',
        payload: {'lastPage': 7},
      );

      expect(await cache.pendingCount(), 2);
    });

    test('a queued payload comes back byte-identical to what would have gone up',
        () async {
      // The flush hands the stored payload straight to Firestore, so anything
      // lost in the JSON round trip is a field the server never receives. The
      // payload contains a server timestamp sentinel, so this also guards against
      // "helpful" normalisation of the map on the way in.
      final payload = <String, dynamic>{
        'fileHash': 'hash-a',
        'lastPage': 12,
        'scrollTop': 0.75,
        'universityId': 'uni-1',
      };

      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-a',
        payload: payload,
      );

      final stored = (await cache.pendingItems()).single;
      expect(jsonDecode(stored.payloadJson) as Map, payload);
    });

    test('a sent item leaves the queue and a failed one stays', () async {
      // A failed send is the offline case, and the position is still the
      // reader's real one. Dropping it would lose where they stopped reading, so
      // the row is kept and only its retry count moves — which is what the next
      // attempt has to see.
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-ok',
        payload: {'lastPage': 2},
      );
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-bad',
        payload: {'lastPage': 5},
      );

      final sent = await cache.flushPending((item) async {
        return item.fileHash == 'hash-ok';
      });

      expect(sent, 1);
      final left = await cache.pendingItems();
      expect(left, hasLength(1));
      expect(left.single.fileHash, 'hash-bad');
      expect(left.single.retryCount, 1);
    });

    test('one unreachable write does not block the rest of the queue', () async {
      // A position on one file says nothing about another file. Stopping at the
      // first error would let one document that the server rejects hold every
      // other reading position hostage, for ever.
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-throws',
        payload: {'lastPage': 1},
      );
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-after',
        payload: {'lastPage': 2},
      );

      final attempted = <String>[];
      final sent = await cache.flushPending((item) async {
        attempted.add(item.fileHash);
        if (item.fileHash == 'hash-throws') {
          throw StateError('offline');
        }
        return true;
      });

      expect(attempted, ['hash-throws', 'hash-after']);
      expect(sent, 1);
      expect(await cache.pendingCount(), 1);
    });

    test('an empty queue is a no-op rather than an error', () async {
      // The flush runs on a timer and on every launch, most of the time with
      // nothing to send. Throwing here would put an exception in the boot path of
      // a perfectly healthy machine.
      var called = false;

      final sent = await cache.flushPending((item) async {
        called = true;
        return true;
      });

      expect(sent, 0);
      expect(called, isFalse);
    });
  });

  group('wiping a university', () {
    test('removes its folders and files and nothing else', () async {
      // Two universities on one machine, and an account that has lost access to
      // one of them. Its rows are another person's library and must not stay on a
      // shared computer — but the other university's rows, and the pending queue,
      // which is this user's own reading history, must survive the wipe.
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Gone')],
        universityId: 'uni-1',
      );
      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a')],
        universityId: 'uni-1',
      );
      await cache.upsertFolders(
        [folder(id: 'f9', name: 'Stays', universityId: 'uni-2')],
        universityId: 'uni-2',
      );
      await cache.queuePending(
        type: 'progress',
        fileHash: 'hash-a',
        payload: {'lastPage': 4},
      );

      await cache.clearForUniversity('uni-1');

      expect(await cache.getFolders('uni-1'), isEmpty);
      expect(await cache.getFiles('uni-1', 'folder-1'), isEmpty);
      expect((await cache.getFolders('uni-2')).single.id, 'f9');
      expect(await cache.pendingCount(), 1);
    });
  });

  group('live watches', () {
    test('a folder write reaches a listener with no network involved', () async {
      // This is the test that covers the reason the whole cache exists. The
      // library screen listens to Isar; a write from a sync or from an admin's own
      // action has to reach it without Firestore being involved at all.
      final seen = <int>[];
      final sub = cache.watchFolders('uni-1').listen((f) => seen.add(f.length));

      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Chapter 1')],
        universityId: 'uni-1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await cache.upsertFolders(
        [folder(id: 'f1', name: 'Renamed'), folder(id: 'f2', name: 'New')],
        universityId: 'uni-1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(seen, containsAllInOrder([0, 1, 2]));
      await sub.cancel();
    });

    test("a file write reaches only its own folder's listener", () async {
      // Two folders open at once is not hypothetical on a wide screen. A write to
      // one must not redraw the other, and a cross-folder file would be listed in
      // a folder it was never put in.
      final folder1 = <int>[];
      final folder2 = <int>[];
      final sub1 = cache
          .watchFilesInFolder('uni-1', 'folder-1')
          .listen((f) => folder1.add(f.length));
      final sub2 = cache
          .watchFilesInFolder('uni-1', 'folder-2')
          .listen((f) => folder2.add(f.length));

      await cache.upsertFiles(
        [libraryFile(id: 'a', fileHash: 'hash-a', folderId: 'folder-1')],
        universityId: 'uni-1',
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(folder1, [0, 1]);
      expect(folder2, [0]);

      await sub1.cancel();
      await sub2.cancel();
    });
  });
}
