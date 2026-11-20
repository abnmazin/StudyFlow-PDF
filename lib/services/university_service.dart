import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';
import 'package:pdfrx/pdfrx.dart' as pdfrx;
import 'package:isar/isar.dart';

import '../models/app_user.dart';
import '../models/university_folder.dart';
import '../models/university_file.dart';
import '../models/university_video.dart';
import '../models/university_stats.dart';
import '../models/isar_models.dart';
import 'file_hash_service.dart';
import 'file_manager_service.dart';
import 'library_sync_service.dart';
import 'university_cache_service.dart';

// ─────────────────────────────────────────────────────────────────────────────
// UniversityService
// Singleton service handling all multi-tenant university backend operations:
//   - Folder CRUD (Admin only for writes, scoped to user's universityId)
//   - File upload/download with hash-based dedup and local cache
//   - Reading progress sync across devices
// ─────────────────────────────────────────────────────────────────────────────

class UniversityService {
  // Singleton
  static final UniversityService _instance = UniversityService._internal();
  factory UniversityService() => _instance;
  UniversityService._internal();

  // ── Dependencies ──────────────────────────────────────────────────────────

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  SupabaseClient get _supabase => Supabase.instance.client;
  final FileManagerService _fileManager = FileManagerService();

  /// The library's offline copy in Isar.
  ///
  /// One owner per backend: this class keeps every Firestore query, and
  /// `UniversityCacheService` keeps every Isar one. The folder and file queries
  /// are therefore written once, in one place, instead of being restated in a
  /// cache class that would have to keep re-implementing the same filters, the
  /// same soft-delete handling and the same ordering.
  ///
  /// `late final` rather than a field initialiser because `FileManagerService()`
  /// is resolved through its own constructor and the cache must not touch its
  /// database before `init()` has opened it.
  late final UniversityCacheService _cache = UniversityCacheService();

  // Bucket name for university PDFs
  static const String _bucketName = 'university-pdfs';

  // ── Internal State ────────────────────────────────────────────────────────

  bool _isInitialized = false;

  /// User must be set via [init] before any operations.
  AppUser? _currentUser;
  AppUser get currentUser {
    final user = _currentUser;
    if (user == null) {
      throw StateError(
        'UniversityService not initialized. Call init(user) first.',
      );
    }
    return user;
  }

  String get _universityId => currentUser.universityId ?? '';
  String get _userId => currentUser.uid;

  // ── Initialization ────────────────────────────────────────────────────────

  /// Must be called once with the authenticated user before any service calls.
  Future<void> init(AppUser user) async {
    if (_isInitialized && _currentUser?.uid == user.uid) {
      if (_currentUser!.role != user.role ||
          _currentUser!.universityId != user.universityId) {
        _currentUser = user;
      }
      return;
    }
    _currentUser = user;
    await _fileManager.init();
    _isInitialized = true;
  }

  /// Update the current user (e.g., after profile refresh).
  void updateUser(AppUser user) {
    _currentUser = user;
  }

  /// Returns true if the service is properly initialized and the user has a universityId.
  /// Use this for graceful fallback instead of catching exceptions.
  bool get isReady =>
      _isInitialized && _currentUser != null && _universityId.isNotEmpty;

  void _ensureInitialized() {
    if (!_isInitialized || _currentUser == null) {
      throw StateError(
        'UniversityService not initialized. Call init(user) first.',
      );
    }
    if (_universityId.isEmpty) {
      debugPrint(
        '⚠️ [UniversityService] User has no universityId assigned. '
        'Skipping university operation.',
      );
      return; // Graceful exit instead of throw — allows read-only fallback
    }
  }

  /// Asserts that the current user is an admin. Throws otherwise.
  void _assertAdmin() {
    if (!currentUser.isAdmin) {
      throw UnsupportedError(
        'Only admins can perform this operation. '
        'Current role: ${currentUser.role}',
      );
    }
  }

  // =========================================================================
  // SECTION 1: FOLDER CRUD
  // =========================================================================

  /// Fetches all folders for the current user's university (excluding soft-deleted).
  Future<List<UniversityFolder>> getFolders() async {
    _ensureInitialized();

    final snapshot = await _firestore
        .collection('university_folders')
        .where('universityId', isEqualTo: _universityId)
        .where('isDeleted', isEqualTo: false)
        .orderBy('sortOrder', descending: false)
        .get();

    final folders = snapshot.docs
        .map((doc) => UniversityFolder.fromFirestore(doc.id, doc.data()))
        .toList();

    debugPrint(
      '📂 [UniversityService] Fetched ${folders.length} folders for university $_universityId',
    );
    return folders;
  }

  /// Live folders for the current user's university, read from the offline cache.
  ///
  /// Isar rather than a Firestore snapshot, which is the whole point of the
  /// cache: with no connection the old stream errored and the reader saw an
  /// error instead of their own library. Writes reach this stream either way —
  /// a sync puts the rows in Isar, and so does every admin write in this class —
  /// so nothing waits on the network to appear.
  Stream<List<UniversityFolder>> streamFolders() {
    _ensureInitialized();
    return _cache.watchFolders(_universityId);
  }

  // =========================================================================
  // SECTION 1.5: DENORMALISED UNIVERSITY STATS
  // =========================================================================
  // The dashboard summary card needs folder/file/video totals without running
  // three collection queries every time the home page opens, so the counts are
  // mirrored onto `universities/{universityId}.stats` and kept in step by the
  // write methods below. `FieldValue.increment` is used rather than a
  // read-modify-write so two admins acting at the same time cannot lose an
  // increment. Every writer of these collections is an admin, and only admins
  // may update the university document, so the same identity performs both
  // sides of the counter update.
  //
  // Counts are soft-delete aware: a document only counts while `isDeleted` is
  // false. `recomputeUniversityStats()` repairs the totals if a client drops
  // a write or a document is edited outside the app.

  static const _statsField = 'stats';
  static const _folderCountField = 'folderCount';
  static const _fileCountField = 'fileCount';
  static const _videoCountField = 'videoCount';

  /// Streams the cached totals. A `null` field means the university document
  /// predates the stats map, so the caller should show a placeholder instead
  /// of a misleading zero.
  Stream<UniversityStats> streamStats() {
    _ensureInitialized();

    return _firestore
        .collection('universities')
        .doc(_universityId)
        .snapshots()
        .map((doc) {
          final stats = doc.data()?[_statsField] as Map<String, dynamic>?;
          if (stats == null) return const UniversityStats();
          int read(String key) {
            final value = stats[key];
            return value is num ? value.toInt() : 0;
          }

          return UniversityStats(
            folderCount: read(_folderCountField),
            fileCount: read(_fileCountField),
            videoCount: read(_videoCountField),
            isPopulated: true,
          );
        });
  }

  /// Applies a relative change to the cached totals. [videoDelta] carries the
  /// folder-delete cascade, where one folder removal can retire many videos.
  Future<void> _bumpStats({
    int folderDelta = 0,
    int fileDelta = 0,
    int videoDelta = 0,
  }) async {
    if (_universityId.isEmpty) return;
    if (folderDelta == 0 && fileDelta == 0 && videoDelta == 0) return;

    final updates = <String, dynamic>{};
    if (folderDelta != 0) {
      updates['$_statsField.$_folderCountField'] = FieldValue.increment(
        folderDelta,
      );
    }
    if (fileDelta != 0) {
      updates['$_statsField.$_fileCountField'] = FieldValue.increment(
        fileDelta,
      );
    }
    if (videoDelta != 0) {
      updates['$_statsField.$_videoCountField'] = FieldValue.increment(
        videoDelta,
      );
    }

    try {
      await _firestore
          .collection('universities')
          .doc(_universityId)
          .set(updates, SetOptions(merge: true));
    } catch (e) {
      // The content write already succeeded, so a counter failure must not
      // surface as a failed upload. `recomputeUniversityStats()` repairs it.
      debugPrint('⚠️ [UniversityService] stats increment failed (ignored): $e');
    }
  }

  /// Recomputes the totals from the real documents and overwrites the cached
  /// ones. Mirrors `backfillSyncCodes()` for the same reason: counters drift
  /// when a write is interrupted.
  Future<UniversityStats> recomputeUniversityStats() async {
    _ensureInitialized();

    Future<int> countLive(String collection) async {
      final snapshot = await _firestore
          .collection(collection)
          .where('universityId', isEqualTo: _universityId)
          .where('isDeleted', isEqualTo: false)
          .count()
          .get();
      return snapshot.count ?? 0;
    }

    final stats = UniversityStats(
      folderCount: await countLive('university_folders'),
      fileCount: await countLive('university_files'),
      videoCount: await countLive('university_videos'),
    );

    await _firestore.collection('universities').doc(_universityId).set({
      _statsField: {
        _folderCountField: stats.folderCount,
        _fileCountField: stats.fileCount,
        _videoCountField: stats.videoCount,
      },
    }, SetOptions(merge: true));

    debugPrint(
      '📊 [UniversityService] Recomputed stats: ${stats.folderCount} folders, '
      '${stats.fileCount} files, ${stats.videoCount} videos',
    );
    return stats;
  }

  /// Creates a new folder (Admin only).
  Future<UniversityFolder> createFolder({
    required String name,
    int sortOrder = 0,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final folderRef = _firestore.collection('university_folders').doc();

    final folder = UniversityFolder(
      id: folderRef.id,
      universityId: _universityId,
      name: name.trim(),
      createdBy: _userId,
      createdAt: DateTime.now(),
      isDeleted: false,
      sortOrder: sortOrder,
    );

    await folderRef.set(folder.toJson());
    await _bumpStats(folderDelta: 1);

    // The library reads from Isar, so an admin's own folder would not appear in
    // their list until the next sync — a rename or a create that visibly does
    // nothing. The cache write is therefore part of every write below, not a
    // background nicety.
    await _cache.upsertFolders([folder], universityId: _universityId);

    debugPrint(
      '📂 [UniversityService] Created folder "${folder.name}" (${folder.id})',
    );
    return folder;
  }

  /// Updates folder metadata (Admin only).
  Future<void> updateFolder({
    required String folderId,
    String? name,
    int? sortOrder,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final updates = <String, dynamic>{};
    if (name != null) updates['name'] = name.trim();
    if (sortOrder != null) updates['sortOrder'] = sortOrder;

    if (updates.isNotEmpty) {
      await _firestore
          .collection('university_folders')
          .doc(folderId)
          .update(updates);

      // Read-modify-write the cached row rather than the partial `updates` map:
      // the row is the only copy of the fields this call was not given, and
      // writing the partial map over it would blank them.
      final cached = await _cache.getFolders(_universityId);
      final index = cached.indexWhere((f) => f.id == folderId);
      if (index != -1) {
        final current = cached[index];
        await _cache.upsertFolders([
          current.copyWith(
            name: name?.trim(),
            sortOrder: sortOrder,
          ),
        ], universityId: _universityId);
      } else {
        // The folder was created on another device and has not been synced yet,
        // so there is no row to update. Leave it to the next sync rather than
        // writing a half-filled one over the server's copy.
        debugPrint(
          '⚠️ [UniversityService] folder $folderId is not cached yet; '
          'the next sync will pick the new name up.',
        );
      }

      debugPrint('📂 [UniversityService] Updated folder $folderId: $updates');
    }
  }

  /// Soft-deletes a folder (Admin only).
  Future<void> deleteFolder(String folderId) async {
    _ensureInitialized();
    _assertAdmin();

    // Soft-delete the folder itself.
    await _firestore.collection('university_folders').doc(folderId).update({
      'isDeleted': true,
    });

    // Also soft-delete any video links inside the folder so they stop
    // showing for every member.
    final videos = await _firestore
        .collection('university_videos')
        .where('universityId', isEqualTo: _universityId)
        .where('folderId', isEqualTo: folderId)
        .where('isDeleted', isEqualTo: false)
        .get();
    final batch = _firestore.batch();
    for (final doc in videos.docs) {
      batch.update(doc.reference, {'isDeleted': true});
    }
    await batch.commit();

    // One folder removal can retire every video link inside it, so the video
    // counter drops by however many the cascade actually touched.
    await _bumpStats(folderDelta: -1, videoDelta: -videos.docs.length);

    // Soft-deleted in the cache rather than removed, so a file still inside the
    // folder keeps a resolvable folder. The listing filters `isDeleted` and the
    // folder disappears from it exactly as it did from the Firestore query.
    final cached = await _cache.getFoldersIncludingDeleted(_universityId);
    final index = cached.indexWhere((f) => f.id == folderId);
    if (index != -1) {
      await _cache.upsertFolders(
        [cached[index].copyWith(isDeleted: true)],
        universityId: _universityId,
      );
    }

    debugPrint('📂 [UniversityService] Soft-deleted folder $folderId');
  }

  // =========================================================================
  // SECTION 2: FILE LISTING
  // =========================================================================

  /// Fetches all files in a specific folder for the current user's university.
  Future<List<UniversityFile>> getFilesInFolder(String folderId) async {
    _ensureInitialized();

    final snapshot = await _firestore
        .collection('university_files')
        .where('universityId', isEqualTo: _universityId)
        .where('folderId', isEqualTo: folderId)
        .where('isDeleted', isEqualTo: false)
        .get();

    return snapshot.docs
        .map((doc) => UniversityFile.fromFirestore(doc.id, doc.data()))
        .toList()
      ..sort(_compareFiles);
  }

  /// Sorts by the manual [UniversityFile.sortOrder] first (drag & drop), then
  /// by upload time (oldest first) so legacy files (all sortOrder 0) keep
  /// their original display order.
  static int _compareFiles(UniversityFile a, UniversityFile b) {
    final byOrder = a.sortOrder.compareTo(b.sortOrder);
    if (byOrder != 0) return byOrder;
    return a.uploadedAt.compareTo(b.uploadedAt);
  }

  /// Streams files in a folder, read from the offline cache.
  ///
  /// Isar for the same reason [streamFolders] is: a folder listing that errors
  /// when the connection drops is a folder the reader cannot browse, which is the
  /// whole failure this work exists to remove. An empty folder and a folder that
  /// has not been synced yet both render as empty, and only the first is real —
  /// `isLibrarySyncing` is what tells the reader apart.
  Stream<List<UniversityFile>> streamFilesInFolder(String folderId) {
    _ensureInitialized();

    return _cache.watchFilesInFolder(_universityId, folderId);
  }

  /// Looks up a university library file by its content hash. Used by the
  /// document settings to surface the per-file sync code for an open PDF
  /// that came from the university library. Returns `null` when the user has
  /// no university, is not inited, or no file matches.
  ///
  /// The cache answers this, not Firestore. The caller is the document settings
  /// of a file that is already open, which means it can be a file that was
  /// opened while offline — and a sync code is what lets the viewer join its
  /// session, so losing it offline would strand the reader in a document they
  /// cannot share.
  Future<UniversityFile?> findUniversityFileByHash(String fileHash) async {
    if (!isReady || fileHash.isEmpty) return null;

    final cached = await _cache.findFileByHash(fileHash);
    if (cached != null) return cached;

    try {
      final snapshot = await _firestore
          .collection('university_files')
          .where('universityId', isEqualTo: _universityId)
          .where('fileHash', isEqualTo: fileHash)
          .where('isDeleted', isEqualTo: false)
          .limit(1)
          .get();
      if (snapshot.docs.isEmpty) return null;
      final file = UniversityFile.fromFirestore(
        snapshot.docs.first.id,
        snapshot.docs.first.data(),
      );
      // Land it in the cache on the way past, so the next lookup of this hash —
      // including the offline one — is a local read.
      await _cache.upsertFiles([file], universityId: _universityId);
      return file;
    } catch (e) {
      debugPrint('⚠️ [UniversityService] findUniversityFileByHash failed: $e');
      return null;
    }
  }

  // =========================================================================
  // SECTION 3: UPLOAD PIPELINE (ADMIN)
  // =========================================================================

  /// Replaces characters that Supabase Storage rejects in object keys
  /// (spaces, non-ASCII/Arabic, reserved symbols) with '_', collapses runs of
  /// '_', and trims leading/trailing '_'. Result uses only [A-Za-z0-9._-].
  String _sanitizeStorageSegment(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')
        .replaceAll(RegExp(r'_+'), '_')
        .replaceAll(RegExp(r'^_+|_+$'), '');
    return cleaned.length > 200 ? cleaned.substring(0, 200) : cleaned;
  }

  /// Sanitizes a display file name for use as the final storage key segment,
  /// keeping the original extension. Falls back to a timestamped ASCII name if
  /// the stem sanitizes to empty (e.g. an all-Arabic name), so the storage path
  /// never ends in '/' or an empty segment (both also trigger InvalidKey).
  String _sanitizeStorageFileName(String fileName) {
    final ext = p.extension(fileName);
    final stem = p.basenameWithoutExtension(fileName);
    final safeStem = _sanitizeStorageSegment(stem);
    final effectiveStem = safeStem.isEmpty
        ? 'file_${DateTime.now().millisecondsSinceEpoch}'
        : safeStem;
    return '$effectiveStem$ext';
  }

  /// Complete upload pipeline:
  /// 1. Compute SHA-256 hash of the selected PDF
  /// 2. Deduplication check against Firestore
  /// 3. Upload file bytes to Supabase `university-pdfs` bucket
  /// 4. Save UniversityFile document to Firestore
  ///
  /// Returns the created [UniversityFile] on success, or throws on failure.
  Future<UniversityFile> uploadPdf({
    required String filePath,
    required String folderId,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final file = File(filePath);
    if (!await file.exists()) {
      throw Exception('File not found: $filePath');
    }

    // ── Step 1: Compute SHA-256 hash ───────────────────────────────────
    debugPrint(
      '📤 [UniversityService] Step 1/4: Computing hash for $filePath...',
    );
    final fileHash = await FileHashService.calculateFileHash(filePath);

    final fileName = p.basename(filePath);
    final fileSize = await file.length();

    // ── Step 2: Deduplication Check ────────────────────────────────────
    debugPrint(
      '📤 [UniversityService] Step 2/4: Checking for duplicate hash...',
    );
    final existing = await _firestore
        .collection('university_files')
        .where('universityId', isEqualTo: _universityId)
        .where('fileHash', isEqualTo: fileHash)
        .where('isDeleted', isEqualTo: false)
        .limit(1)
        .get();

    if (existing.docs.isNotEmpty) {
      final dupFile = UniversityFile.fromFirestore(
        existing.docs.first.id,
        existing.docs.first.data(),
      );
      throw Exception(
        'File already exists in this university.\n'
        'File: "${dupFile.name}"\n'
        'Folder ID: ${dupFile.folderId}\n'
        'Hash: ${fileHash.substring(0, 16)}...',
      );
    }

    // ── Step 3: Upload to Supabase Storage ─────────────────────────────
    debugPrint('📤 [UniversityService] Step 3/4: Uploading to Supabase...');
    // Supabase Storage rejects keys with spaces/non-ASCII chars (HTTP 400
    // "Invalid key"), so the storage path is sanitized while the original
    // display name is kept in Firestore.
    final safeFolderId = _sanitizeStorageSegment(folderId);
    final safeFileName = _sanitizeStorageFileName(fileName);
    final storagePath = '$_universityId/folders/$safeFolderId/$safeFileName';

    if (storagePath != '$_universityId/folders/$folderId/$fileName') {
      debugPrint(
        '⚠️ [UniversityService] Storage key sanitized: '
        '"$fileName" ($folderId) -> "$safeFileName" ($safeFolderId)',
      );
    }

    final bytes = await file.readAsBytes();

    await _supabase.storage
        .from(_bucketName)
        .uploadBinary(
          storagePath,
          bytes,
          fileOptions: FileOptions(
            upsert: false,
            contentType: 'application/pdf',
          ),
        );

    debugPrint('📤 [UniversityService] Uploaded to storage path: $storagePath');

    // Optionally compute page count using pdfrx
    int? totalPages;
    try {
      final pdfDoc = await pdfrx.PdfDocument.openFile(filePath);
      totalPages = pdfDoc.pages.length;
      await pdfDoc.dispose();
      debugPrint('📤 [UniversityService] PDF pages: $totalPages');
    } catch (e) {
      debugPrint('⚠️ [UniversityService] Could not extract page count: $e');
    }

    // ── Step 4: Save Firestore document ────────────────────────────────
    debugPrint('📤 [UniversityService] Step 4/4: Saving Firestore record...');
    final fileRef = _firestore.collection('university_files').doc();

    // Every uploaded file gets its own sync code for the library sync.
    final syncCode = await _generateUniqueSyncCode();

    // New files append at the end of the folder (manual drag & drop order).
    int sortOrder = 0;
    try {
      sortOrder = (await getFilesInFolder(folderId)).length;
    } catch (e) {
      debugPrint('⚠️ [UniversityService] Could not compute sortOrder: $e');
    }

    final universityFile = UniversityFile(
      id: fileRef.id,
      universityId: _universityId,
      folderId: folderId,
      name: fileName,
      fileHash: fileHash,
      storagePath: storagePath,
      sizeBytes: fileSize,
      mimeType: 'application/pdf',
      uploadedBy: _userId,
      uploadedAt: DateTime.now(),
      totalPages: totalPages,
      isDeleted: false,
      syncCode: syncCode,
      sortOrder: sortOrder,
    );

    await fileRef.set(universityFile.toJson());
    await _bumpStats(fileDelta: 1);

    // Straight into the cache, so the new file is in the folder's listing
    // without waiting for a sync that would be minutes away at best.
    await _cache.upsertFiles(
      [universityFile],
      universityId: _universityId,
    );

    debugPrint(
      '✅ [UniversityService] Upload complete: "$fileName" '
      '(hash: ${fileHash.substring(0, 16)}..., size: ${_formatBytes(fileSize)})',
    );
    return universityFile;
  }

  // =========================================================================
  // SECTION 3.5: PER-FILE SYNC CODES
  // =========================================================================

  /// Generates a 6-char sync code unique among this university's files.
  Future<String> _generateUniqueSyncCode() async {
    final existing = await _firestore
        .collection('university_files')
        .where('universityId', isEqualTo: _universityId)
        .get();
    final codes = existing.docs
        .map((d) => (d.data()['syncCode'] ?? '').toString())
        .where((c) => c.isNotEmpty)
        .toSet();

    for (var attempt = 0; attempt < 6; attempt++) {
      final code = LibrarySyncService.generateSyncCode();
      if (!codes.contains(code)) return code;
    }
    return 'FILE${DateTime.now().millisecondsSinceEpoch % 1000000}';
  }

  /// Backfills a sync code onto every already-uploaded file of this university
  /// that is missing one. Admin only. Returns the number of files updated.
  Future<int> backfillSyncCodes() async {
    _ensureInitialized();
    _assertAdmin();

    final snapshot = await _firestore
        .collection('university_files')
        .where('universityId', isEqualTo: _universityId)
        .where('isDeleted', isEqualTo: false)
        .get();

    var count = 0;
    for (final doc in snapshot.docs) {
      final syncCode = (doc.data()['syncCode'] ?? '').toString();
      if (syncCode.isNotEmpty) continue;
      try {
        final code = await _generateUniqueSyncCode();
        await _firestore.collection('university_files').doc(doc.id).update({
          'syncCode': code,
        });
        count++;
        debugPrint(
          '📡 [UniversityService] Backfilled syncCode "$code" for file ${doc.id}',
        );
      } catch (e) {
        debugPrint('⚠️ [UniversityService] Backfill failed for ${doc.id}: $e');
      }
    }

    if (count > 0) {
      debugPrint(
        '✅ [UniversityService] Backfilled $count file(s) with sync codes.',
      );
    }
    return count;
  }

  // =========================================================================
  // SECTION 4: DOWNLOAD & LOCAL CACHE PIPELINE (STUDENT)
  // =========================================================================

  /// Lightweight download: downloads bytes from Supabase to a temp path
  /// in getApplicationDocumentsDirectory. Does NOT insert into Isar —
  /// the UI layer calls FileManagerService.importAndOpenPdf() to finalize.
  ///
  /// NOTE: Uses getPublicUrl() + http.get() to avoid Supabase RLS auth issues.
  /// The bucket 'university-pdfs' must have public download enabled, with
  /// path-based access controlled via Supabase Storage RLS.
  Future<String> downloadPdfToLocal(UniversityFile file) async {
    _ensureInitialized();

    // A copy already on disk is byte for byte what the network would deliver,
    // so this is the one place that has to be idempotent. Two callers, or the
    // same caller twice, must never fetch the same PDF again, and callers that
    // forgot to check first could not be trusted not to.
    final existing = await getDownloadedPath(file);
    if (existing != null) {
      debugPrint(
        '📥 [UniversityService] ${file.name} is already on disk, not '
        'fetching again: $existing',
      );
      return existing;
    }

    debugPrint(
      '📥 [UniversityService] downloadPdfToLocal: ${file.name} '
      '(hash: ${file.fileHash.substring(0, 16)}...)',
    );

    final publicUrl = _supabase.storage
        .from(_bucketName)
        .getPublicUrl(file.storagePath);

    final response = await http.get(Uri.parse(publicUrl));
    if (response.statusCode != 200) {
      throw Exception(
        'Failed to download PDF: HTTP ${response.statusCode} — $publicUrl',
      );
    }

    // Save to permanent app documents directory (not temp)
    final appDocDir = await getApplicationDocumentsDirectory();
    final uniDir = Directory(p.join(appDocDir.path, 'university_pdfs'));
    await uniDir.create(recursive: true);

    // Use original filename to avoid duplicates
    final fileName = file.storagePath.split('/').last;
    final savedFile = File(p.join(uniDir.path, fileName));
    await savedFile.writeAsBytes(response.bodyBytes);

    debugPrint(
      '✅ [UniversityService] Downloaded to: ${savedFile.path} '
      '(${_formatBytes(response.bodyBytes.length)})',
    );
    return savedFile.path;
  }

  /// Full download pipeline:
  /// 1. Check local Isar DB for existing [PdfDocument] by fileHash
  /// 2. If found and file exists on disk → return local path (already cached)
  /// 3. If missing → download from Supabase, save to local docs dir,
  ///    insert PdfDocument into Isar, return the local path
  ///
  /// Returns the local file path where the PDF is available.
  Future<String> downloadPdf(UniversityFile universityFile) async {
    _ensureInitialized();

    // ── Step 1: Check local Isar cache by fileHash ─────────────────────
    debugPrint(
      '📥 [UniversityService] Checking local cache for hash: '
      '${universityFile.fileHash.substring(0, 16)}...',
    );

    final existingDoc = await _fileManager.isar.pdfDocuments
        .filter()
        .fileHashEqualTo(universityFile.fileHash)
        .findFirst();

    if (existingDoc != null) {
      final localPath = existingDoc.workingPath ?? existingDoc.originalPath;
      final fileExists = await File(localPath).exists();
      if (fileExists) {
        debugPrint(
          '✅ [UniversityService] File already cached locally: $localPath',
        );
        // Touch the lastOpenedAt timestamp
        await _fileManager.isar.writeTxn(() async {
          existingDoc.lastOpenedAt = DateTime.now();
          await _fileManager.isar.pdfDocuments.put(existingDoc);
        });
        return localPath;
      }
    }

    // ── Step 2: Download from Supabase Storage ─────────────────────────
    debugPrint('📥 [UniversityService] Downloading from Supabase Storage...');

    final appDocDir = await getApplicationDocumentsDirectory();
    final universityDir = Directory(
      p.join(appDocDir.path, 'StudyFlowPdf', 'UniversityCache'),
    );
    await universityDir.create(recursive: true);

    // Use hash as filename for stable cross-device identity
    final safeFilename = 'sha256_${universityFile.fileHash}.pdf';
    final localFilePath = p.join(universityDir.path, safeFilename);

    final localFile = File(localFilePath);

    // Download from Supabase via public URL (avoids RLS auth issues with anon key)
    final publicUrl = _supabase.storage
        .from(_bucketName)
        .getPublicUrl(universityFile.storagePath);

    final httpResponse = await http.get(Uri.parse(publicUrl));
    if (httpResponse.statusCode != 200) {
      throw Exception(
        'Failed to download PDF: HTTP ${httpResponse.statusCode} — $publicUrl',
      );
    }

    // Write bytes to local file
    await localFile.writeAsBytes(httpResponse.bodyBytes);

    debugPrint(
      '📥 [UniversityService] Downloaded to: $localFilePath '
      '(${_formatBytes(httpResponse.bodyBytes.length)})',
    );

    // ── Step 3: Create local PdfDocument record in Isar ───────────────
    final uuid = const Uuid().v4();

    final newDoc = PdfDocument.create(
      uuid: uuid,
      originalPath: localFilePath,
      originalDisplayName: universityFile.name,
      workingPath: localFilePath,
      workingCreatedAt: DateTime.now(),
      workingModifiedAt: DateTime.now(),
      lastOpenedAt: DateTime.now(),
      fileHash: universityFile.fileHash,
      totalPages: universityFile.totalPages ?? 0,
      fileSize: universityFile.sizeBytes,
    );

    await _fileManager.isar.writeTxn(() async {
      await _fileManager.isar.pdfDocuments.put(newDoc);
    });

    debugPrint(
      '✅ [UniversityService] Cached in Isar as PdfDocument(uuid: $uuid)',
    );
    return localFilePath;
  }

  /// Checks if a file is already cached locally (without downloading).
  Future<bool> isFileCachedLocally(String fileHash) async {
    _ensureInitialized();

    final existing = await _fileManager.isar.pdfDocuments
        .filter()
        .fileHashEqualTo(fileHash)
        .findFirst();

    if (existing == null) return false;

    final path = existing.workingPath ?? existing.originalPath;
    return File(path).exists();
  }

  /// Returns the local path if the file is cached, or null.
  Future<String?> getCachedPath(String fileHash) async {
    _ensureInitialized();

    final existing = await _fileManager.isar.pdfDocuments
        .filter()
        .fileHashEqualTo(fileHash)
        .findFirst();

    if (existing == null) return null;

    final path = existing.workingPath ?? existing.originalPath;
    final fileExists = await File(path).exists();
    if (fileExists) return path;
    return null;
  }

  /// The directory downloaded library PDFs are kept in.
  Future<Directory> _downloadedDir() async {
    final appDocDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(appDocDir.path, 'university_pdfs'));
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Filename a library file occupies inside `university_pdfs` once it has been
  /// downloaded. The storage key's basename is authoritative because that is
  /// the name the bytes were written under; the display name is only a fallback
  /// for a record whose storage path is malformed. Every disk lookup and every
  /// "is it downloaded?" test has to agree on this one rule, or a file can be
  /// on disk and still be reported as missing.
  static String downloadedBasenameFor(UniversityFile file) {
    final name = file.storagePath.split('/').last;
    return name.isEmpty ? file.name : name;
  }

  /// The on-disk path a library file occupies once downloaded, whether or not
  /// it still has a local database record.
  String _downloadedPathFor(Directory dir, UniversityFile file) {
    return p.join(dir.path, downloadedBasenameFor(file));
  }

  /// Local path of an already-downloaded file, or null when it has to be
  /// fetched. This asks the disk only, with no database and no network, so a
  /// file that is present opens instantly and while offline even if its local
  /// record is missing.
  Future<String?> getDownloadedPath(UniversityFile file) async {
    try {
      final dir = await _downloadedDir();
      final path = _downloadedPathFor(dir, file);
      if (await File(path).exists()) return path;
      debugPrint(
        '📥 [UniversityService] no copy of ${file.name} at $path '
        '(looked for "${file.storagePath.split('/').last}").',
      );
      return null;
    } catch (e) {
      debugPrint(
        '📥 [UniversityService] disk lookup for ${file.name} failed: $e',
      );
      return null;
    }
  }

  /// Basenames of every library PDF already sitting on disk, so a listing can
  /// tell downloaded files from the rest without one database read per file.
  Future<Set<String>> getDownloadedFileNames() async {
    try {
      final dir = await _downloadedDir();
      final names = <String>{};
      await for (final entity in dir.list()) {
        if (entity is File) names.add(p.basename(entity.path));
      }
      return names;
    } catch (_) {
      return <String>{};
    }
  }

  /// The [UniversityFile.fileHash] of every file in [files] that already exists
  /// on disk, given the [onDiskNames] listing from [getDownloadedFileNames].
  ///
  /// Deliberately a pure function taking the listing instead of fetching it:
  /// that fetch returns an empty set when the directory cannot be read, and if
  /// this were fused into it an unreadable directory would silently clear every
  /// "downloaded" mark on screen. Callers keep their own fetch, so a transient
  /// failure is theirs to interpret.
  static Set<String> downloadedHashesIn(
    Set<String> onDiskNames,
    Iterable<UniversityFile> files,
  ) {
    final result = <String>{};
    for (final file in files) {
      if (onDiskNames.contains(downloadedBasenameFor(file)) ||
          onDiskNames.contains(file.name)) {
        result.add(file.fileHash);
      }
    }
    return result;
  }

  // =========================================================================
  // SECTION 5: READING PROGRESS SYNC (CROSS-DEVICE)
  // =========================================================================

  /// Writes the current reading progress: to the cloud when that is possible,
  /// and to the queue when it is not.
  /// Firestore doc path: `university_file_progress/{fileHash}_{userId}`
  ///
  /// This was the app's one silently-lost write: the caller fires it with
  /// `unawaited` on every scroll settle, so a device that went offline mid-read
  /// simply dropped the position and reopened at the old page next time. A
  /// failure now queues the payload instead of throwing it away, and
  /// [flushPendingProgress] sends it when the device is back.
  Future<void> saveReadingProgress({
    required String fileHash,
    required int lastPage,
    required double scrollTop,
  }) async {
    _ensureInitialized();

    final payload = <String, dynamic>{
      'fileHash': fileHash,
      'userId': _userId,
      'universityId': _universityId,
      'lastPage': lastPage,
      'scrollTop': scrollTop,
      'lastReadAt': FieldValue.serverTimestamp(),
      'deviceId': _currentUser?.primaryDeviceId ?? '',
    };

    final progressId = '${fileHash}_$_userId';
    final progressRef = _firestore
        .collection('university_file_progress')
        .doc(progressId);

    try {
      await progressRef.set(payload, SetOptions(merge: true));
      debugPrint(
        '📖 [UniversityService] Saved progress for file '
        '${fileHash.substring(0, 12)}... → page $lastPage, scroll $scrollTop',
      );
    } catch (e) {
      // The payload is queued exactly as it was going to be written, so the send
      // that eventually goes up is the same write and not a reconstruction of it.
      await _cache.queuePending(
        type: _pendingProgress,
        fileHash: fileHash,
        payload: payload,
      );
      debugPrint(
        '📴 [UniversityService] Offline: progress for '
        '${fileHash.substring(0, 12)}... queued (page $lastPage). $e',
      );
    }
  }

  /// Reads the reading progress from Firestore, falling back to the queue.
  /// Returns a map with `lastPage` and `scrollTop`, or null if no progress exists.
  ///
  /// The fallback is what makes a file open at the right page while offline. The
  /// queued row is this device's own last attempt, so it is the freshest answer
  /// available — and on the next successful sync it is gone, replaced by the copy
  /// in Firestore that the flush wrote.
  Future<Map<String, dynamic>?> getReadingProgress({
    required String fileHash,
  }) async {
    _ensureInitialized();

    final progressId = '${fileHash}_$_userId';
    final progressRef = _firestore
        .collection('university_file_progress')
        .doc(progressId);

    try {
      final doc = await progressRef.get();

      if (!doc.exists || doc.data() == null) {
        debugPrint(
          '📖 [UniversityService] No saved progress for file '
          '${fileHash.substring(0, 12)}...',
        );
        return await _queuedProgress(fileHash);
      }

      final data = doc.data()!;
      debugPrint(
        '📖 [UniversityService] Restored progress for file '
        '${fileHash.substring(0, 12)}... '
        '→ page ${data['lastPage']}, scroll ${data['scrollTop']}',
      );
      return {
        'lastPage': data['lastPage'] ?? 1,
        'scrollTop': (data['scrollTop'] as num?)?.toDouble() ?? 0.0,
      };
    } catch (e) {
      debugPrint(
        '📴 [UniversityService] Reading progress for '
        '${fileHash.substring(0, 12)}... failed, using the queued position: $e',
      );
      return _queuedProgress(fileHash);
    }
  }

  /// The queued position for a file, or null when nothing is waiting for it.
  Future<Map<String, dynamic>?> _queuedProgress(String fileHash) async {
    for (final item in await _cache.pendingItems()) {
      if (item.type == _pendingProgress && item.fileHash == fileHash) {
        final payload = jsonDecode(item.payloadJson) as Map<String, dynamic>;
        debugPrint(
          '📴 [UniversityService] Restored offline progress for '
          '${fileHash.substring(0, 12)}... '
          '→ page ${payload['lastPage']}, scroll ${payload['scrollTop']}',
        );
        return {
          'lastPage': payload['lastPage'] ?? 1,
          'scrollTop': (payload['scrollTop'] as num?)?.toDouble() ?? 0.0,
        };
      }
    }
    return null;
  }

  /// Streams reading progress in real-time (for cross-device live sync).
  Stream<Map<String, dynamic>?> streamReadingProgress({
    required String fileHash,
  }) {
    _ensureInitialized();

    final progressId = '${fileHash}_$_userId';
    return _firestore
        .collection('university_file_progress')
        .doc(progressId)
        .snapshots()
        .map((snapshot) {
          if (!snapshot.exists || snapshot.data() == null) return null;
          final data = snapshot.data()!;
          return {
            'lastPage': data['lastPage'] ?? 1,
            'scrollTop': (data['scrollTop'] as num?)?.toDouble() ?? 0.0,
          };
        });
  }

  /// Deletes reading progress (e.g., when user removes a file from their device).
  Future<void> deleteReadingProgress({required String fileHash}) async {
    _ensureInitialized();

    final progressId = '${fileHash}_$_userId';
    await _firestore
        .collection('university_file_progress')
        .doc(progressId)
        .delete();

    debugPrint(
      '🗑️ [UniversityService] Deleted reading progress for file '
      '${fileHash.substring(0, 12)}...',
    );
  }

  // =========================================================================
  // SECTION 5.5: OFFLINE-FIRST LIBRARY (ISAR IS THE READ LAYER)
  // =========================================================================
  // The rule this section exists to keep: Isar answers every read of the library
  // and Firestore answers none of them. That is what lets the app open with no
  // connection and show the reader their own library instead of an error.
  //
  // Two things still have to reach the network, and both are writes this device
  // owns: the periodic fetch that refreshes the cache, and the queue of reading
  // positions that could not go up. The timer that calls them lives in
  // `AppProvider`, because that is what knows a user is signed in.

  /// The queue's item kind for a reading position. A constant because it is
  /// written into `PendingSyncItem.queueKey` as `progress:<hash>` and read back
  /// out of the same column: a typo in one place would write a row the flush
  /// never claims, and a position would sit in the queue for ever.
  static const String _pendingProgress = 'progress';

  /// How long the cache is trusted before another fetch is worth attempting.
  /// Five minutes is the same interval the account monitor uses, and the reason
  /// is the same: often enough that a change made on another device shows up
  /// while the reader is still working, rare enough that a phone on a metered
  /// connection is not asked to fetch a library every minute.
  static const Duration librarySyncInterval = Duration(minutes: 5);

  bool _isLibrarySyncRunning = false;

  /// True while a library fetch is in flight, so two callers cannot start two.
  bool get isLibrarySyncing => _isLibrarySyncRunning;

  DateTime? _lastLibrarySyncAt;

  /// Fetches every folder and every file this university holds into the cache.
  ///
  /// Folders first, then one file query per folder, because that is what
  /// `university_files` is keyed by and a single query per university would pull
  /// every file of every folder — including the ones this member cannot open.
  /// A failure part-way through keeps what was already written: Isar writes as it
  /// goes, so a half-finished sync leaves a half-fresh cache rather than an
  /// empty one, which is the better of the two to show a reader.
  Future<void> syncFoldersAndFiles() async {
    if (!isReady) return;
    if (_isLibrarySyncRunning) {
      debugPrint('☁️ [UniversityService] A library sync is already running.');
      return;
    }
    _isLibrarySyncRunning = true;
    final universityId = _universityId;
    try {
      final folders = await getFolders();
      await _cache.upsertFolders(folders, universityId: universityId);

      var fileCount = 0;
      for (final folder in folders) {
        if (folder.isDeleted) continue;
        final files = await getFilesInFolder(folder.id);
        if (files.isEmpty) continue;
        await _cache.upsertFiles(files, universityId: universityId);
        fileCount += files.length;
      }

      _lastLibrarySyncAt = DateTime.now();
      debugPrint(
        '☁️ [UniversityService] Library cached: ${folders.length} folders, '
        '$fileCount files.',
      );
    } finally {
      _isLibrarySyncRunning = false;
    }
  }

  /// The one call the app makes on launch and on every background tick: push
  /// what is owed, then pull what is new.
  ///
  /// The order is not cosmetic. A queued position is the reader's *latest*
  /// position, so it has to go up before a fetch can overwrite anything the
  /// cache holds; and the flush has to be attempted whatever the fetch does,
  /// because a sync that fails while the queue succeeds is still a successful
  /// reconnect as far as the reader is concerned.
  ///
  /// Never throws. It is called from a timer, where an exception would be an
  /// unhandled error printed once every five minutes with nothing in the app
  /// able to act on it.
  Future<void> ensureCached({bool force = false}) async {
    if (!isReady) return;

    try {
      await flushPendingProgress();
    } catch (e) {
      debugPrint('⚠️ [UniversityService] Queue flush failed: $e');
    }

    final last = _lastLibrarySyncAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < librarySyncInterval) {
      return;
    }

    try {
      await syncFoldersAndFiles();
    } catch (e) {
      // Offline is the expected case here, not the exceptional one: the cache
      // is already in Isar and the reader never sees this.
      debugPrint(
        '📴 [UniversityService] Library sync failed, serving the cache: $e',
      );
    }
  }

  /// Runs one fetch immediately and reports whether it reached the server.
  ///
  /// The difference from [ensureCached] is that `ensureCached` is deliberately
  /// quiet and rate-limited, which is right for a timer and wrong for a button.
  /// A reader who taps "download now" needs an answer either way — silence would
  /// leave them tapping again.
  Future<bool> retryLibrarySync() async {
    if (!isReady) return false;
    await flushPendingProgress();
    try {
      await syncFoldersAndFiles();
      return true;
    } catch (e) {
      debugPrint('📴 [UniversityService] Manual library retry failed: $e');
      return false;
    }
  }

  /// Sends every queued reading position and returns how many went up.
  Future<int> flushPendingProgress() async {
    if (!isReady) return 0;
    return _cache.flushPending((item) async {
      final payload =
          jsonDecode(item.payloadJson) as Map<String, dynamic>;
      await _firestore
          .collection('university_file_progress')
          .doc('${item.fileHash}_$_userId')
          .set(payload, SetOptions(merge: true));
      return true;
    });
  }

  /// When this device last fetched the library from the server, or null if it
  /// never has. Null is what lets the library screen say "not synced yet" instead
  /// of "this folder is empty", which are different problems with different fixes.
  Future<DateTime?> lastSyncedLibraryAt() async {
    if (!isReady) return null;
    return _cache.lastSyncedAt(_universityId);
  }

  /// How many writes are waiting to go up. Surfaced next to the library so a
  /// position that has not reached the cloud yet is visible rather than implied.
  Future<int> pendingSyncCount() => _cache.pendingCount();

  /// Drops the offline copy of one university's library.
  ///
  /// Called when an account is kicked or removed: the rows belong to a person who
  /// should no longer be able to read this device's copy of their university, and
  /// a cache with no owner is exactly the thing a shared machine should not keep.
  /// The pending queue is left alone on purpose — a reading position is the user's
  /// own work, and dropping it would lose reading history over a logout.
  Future<void> clearOfflineLibrary() async {
    if (_universityId.isEmpty) return;
    await _cache.clearForUniversity(_universityId);
  }

  // =========================================================================
  // SECTION 6: REORDER + UTILITY
  // =========================================================================

  /// Reorders two folders via drag & drop (Admin only). The dragged folder is
  /// moved in front of the target folder; dense `sortOrder` 0..n-1 is
  /// batch-written to every folder so the order syncs to all members.
  Future<void> reorderFolders({
    required String draggedFolderId,
    required String targetFolderId,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final folders = await getFolders();
    final draggedIndex = folders.indexWhere((f) => f.id == draggedFolderId);
    final targetIndex = folders.indexWhere((f) => f.id == targetFolderId);
    if (draggedIndex == -1 || targetIndex == -1) return;

    final dragged = folders.removeAt(draggedIndex);
    folders.insert(targetIndex, dragged);

    final batch = _firestore.batch();
    for (var i = 0; i < folders.length; i++) {
      if (folders[i].sortOrder == i) continue;
      batch.update(
        _firestore.collection('university_folders').doc(folders[i].id),
        {'sortOrder': i},
      );
    }
    await batch.commit();

    // Both folder orders are written to the cache from the same list that was
    // written to Firestore, so the reader's ordering matches the server's the
    // moment the drag ends rather than after the next sync.
    final ordered = [
      for (var i = 0; i < folders.length; i++) folders[i].copyWith(sortOrder: i),
    ];
    await _cache.upsertFolders(ordered, universityId: _universityId);

    debugPrint(
      '📂 [UniversityService] Reordered folders (dragged=$draggedFolderId).',
    );
  }

  /// Reorders two files within a folder via drag & drop (Admin only). Dense
  /// `sortOrder` 0..n-1 is batch-written so the order syncs to all members.
  Future<void> reorderFiles({
    required String folderId,
    required String draggedFileId,
    required String targetFileId,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final files = await getFilesInFolder(folderId);
    final draggedIndex = files.indexWhere((f) => f.id == draggedFileId);
    final targetIndex = files.indexWhere((f) => f.id == targetFileId);
    if (draggedIndex == -1 || targetIndex == -1) return;

    final dragged = files.removeAt(draggedIndex);
    files.insert(targetIndex, dragged);

    final batch = _firestore.batch();
    for (var i = 0; i < files.length; i++) {
      if (files[i].sortOrder == i) continue;
      batch.update(_firestore.collection('university_files').doc(files[i].id), {
        'sortOrder': i,
      });
    }
    await batch.commit();

    final ordered = [
      for (var i = 0; i < files.length; i++) files[i].copyWith(sortOrder: i),
    ];
    await _cache.upsertFiles(ordered, universityId: _universityId);

    debugPrint(
      '🗂️ [UniversityService] Reordered files in $folderId (dragged=$draggedFileId).',
    );
  }

  /// Deletes a university file (Admin only). Removes the PDF object from the
  /// Supabase `university-pdfs` bucket (best-effort), then soft-deletes the
  /// Firestore doc so the stream removes it for every member.
  Future<void> deleteFile(UniversityFile file) async {
    _ensureInitialized();
    _assertAdmin();

    if (file.storagePath.isNotEmpty) {
      try {
        await _supabase.storage.from(_bucketName).remove([file.storagePath]);
        debugPrint(
          '🗄️ [UniversityService] Removed storage object: ${file.storagePath}',
        );
      } catch (e) {
        debugPrint(
          '⚠️ [UniversityService] Storage remove failed (ignored): $e',
        );
      }
    }

    await _firestore.collection('university_files').doc(file.id).update({
      'isDeleted': true,
    });
    await _bumpStats(fileDelta: -1);

    // Flagged in the cache rather than removed, for the reason
    // `deleteFolder` gives: the row is the only thing that still knows which
    // folder and which storage path this file had.
    await _cache.upsertFiles(
      [file.copyWith(isDeleted: true)],
      universityId: _universityId,
    );

    debugPrint(
      '🗑️ [UniversityService] Deleted file ${file.id} ("${file.name}")',
    );
  }

  // =========================================================================
  // SECTION 7: VIDEO LINKS (YouTube)
  // Videos live in the `university_videos` collection, separate from PDFs.
  // =========================================================================

  /// Extracts the 11-char YouTube video ID from a wide range of URL formats
  /// (`watch?v=`, `youtu.be/`, `/shorts/`, `/embed/`, `/live/`, `m.youtube.com`).
  /// Returns `null` when the URL is not a valid YouTube watch link.
  static String? videoIdFromUrl(String input) {
    final text = input.trim();
    if (text.isEmpty) return null;

    final uri = Uri.tryParse(text);
    if (uri == null) return null;

    final host = uri.host.toLowerCase();
    final isYouTube =
        host == 'youtube.com' ||
        host == 'www.youtube.com' ||
        host == 'm.youtube.com' ||
        host == 'youtu.be' ||
        host == 'www.youtu.be' ||
        host.endsWith('.youtube.com');
    if (!isYouTube) return null;

    // ?v=<id>
    final queryId = uri.queryParameters['v'];
    if (queryId != null && _isValidVideoId(queryId)) return queryId;

    // youtu.be/<id>
    if (host.contains('youtu.be')) {
      final seg = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : '';
      if (_isValidVideoId(seg)) return seg;
    }

    // /shorts/<id> | /embed/<id> | /live/<id> | /v/<id> | /watch/<id>
    final segments = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segments.length >= 2) {
      const kinds = {'shorts', 'embed', 'live', 'v', 'watch'};
      if (kinds.contains(segments[0]) && _isValidVideoId(segments[1])) {
        return segments[1];
      }
    }
    return null;
  }

  static bool _isValidVideoId(String id) {
    return RegExp(r'^[A-Za-z0-9_-]{11}$').hasMatch(id);
  }

  /// Converts any supported YouTube URL into a canonical watch URL.
  static String normalizeVideoUrl(String url) {
    final id = videoIdFromUrl(url);
    if (id == null) {
      throw FormatException('رابط يوتيوب غير صالح');
    }
    return 'https://www.youtube.com/watch?v=$id';
  }

  /// Adds a YouTube video link to a folder (Admin only).
  Future<UniversityVideo> addVideo({
    required String folderId,
    required String title,
    required String videoUrl,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final id = videoIdFromUrl(videoUrl);
    if (id == null) {
      throw FormatException(
        'رابط يوتيوب غير صالح. تأكد من الرابط ثم أعد المحاولة.',
      );
    }

    final ref = _firestore.collection('university_videos').doc();

    // New videos append at the end of the folder (manual drag & drop order).
    int sortOrder = 0;
    try {
      sortOrder = (await getVideosInFolder(folderId)).length;
    } catch (e) {
      debugPrint(
        '⚠️ [UniversityService] Could not compute video sortOrder: $e',
      );
    }

    final video = UniversityVideo(
      id: ref.id,
      universityId: _universityId,
      folderId: folderId,
      title: title.trim().isEmpty ? 'درس فيديو' : title.trim(),
      videoId: id,
      videoUrl: 'https://www.youtube.com/watch?v=$id',
      uploadedBy: _userId,
      uploadedAt: DateTime.now(),
      isDeleted: false,
      sortOrder: sortOrder,
    );

    await ref.set(video.toJson());
    await _bumpStats(videoDelta: 1);

    debugPrint(
      '🎬 [UniversityService] Added video ${ref.id} (videoId=$id) to $folderId',
    );
    return video;
  }

  /// Fetches all videos in a specific folder for the current user's university.
  Future<List<UniversityVideo>> getVideosInFolder(String folderId) async {
    _ensureInitialized();

    final snapshot = await _firestore
        .collection('university_videos')
        .where('universityId', isEqualTo: _universityId)
        .where('folderId', isEqualTo: folderId)
        .where('isDeleted', isEqualTo: false)
        .get();

    return snapshot.docs
        .map((doc) => UniversityVideo.fromFirestore(doc.id, doc.data()))
        .toList()
      ..sort(_compareVideos);
  }

  /// Sorts by the manual [UniversityVideo.sortOrder] first (drag & drop), then
  /// by upload time.
  static int _compareVideos(UniversityVideo a, UniversityVideo b) {
    final byOrder = a.sortOrder.compareTo(b.sortOrder);
    if (byOrder != 0) return byOrder;
    return a.uploadedAt.compareTo(b.uploadedAt);
  }

  /// Streams videos in a folder in real-time.
  Stream<List<UniversityVideo>> streamVideosInFolder(String folderId) {
    _ensureInitialized();

    return _firestore
        .collection('university_videos')
        .where('universityId', isEqualTo: _universityId)
        .where('folderId', isEqualTo: folderId)
        .where('isDeleted', isEqualTo: false)
        .snapshots()
        .map(
          (snapshot) =>
              snapshot.docs
                  .map(
                    (doc) => UniversityVideo.fromFirestore(doc.id, doc.data()),
                  )
                  .toList()
                ..sort(_compareVideos),
        );
  }

  /// Deletes a university video link (Admin only). Videos have no storage
  /// object to remove, so this soft-deletes the Firestore doc directly.
  Future<void> deleteVideo(UniversityVideo video) async {
    _ensureInitialized();
    _assertAdmin();

    await _firestore.collection('university_videos').doc(video.id).update({
      'isDeleted': true,
    });
    await _bumpStats(videoDelta: -1);

    debugPrint(
      '🗑️ [UniversityService] Deleted video ${video.id} ("${video.title}")',
    );
  }

  /// Reorders two videos within a folder via drag & drop (Admin only). Dense
  /// `sortOrder` 0..n-1 is batch-written so the order syncs to all members.
  Future<void> reorderVideos({
    required String folderId,
    required String draggedVideoId,
    required String targetVideoId,
  }) async {
    _ensureInitialized();
    _assertAdmin();

    final videos = await getVideosInFolder(folderId);
    final draggedIndex = videos.indexWhere((v) => v.id == draggedVideoId);
    final targetIndex = videos.indexWhere((v) => v.id == targetVideoId);
    if (draggedIndex == -1 || targetIndex == -1) return;

    final dragged = videos.removeAt(draggedIndex);
    videos.insert(targetIndex, dragged);

    final batch = _firestore.batch();
    for (var i = 0; i < videos.length; i++) {
      if (videos[i].sortOrder == i) continue;
      batch.update(
        _firestore.collection('university_videos').doc(videos[i].id),
        {'sortOrder': i},
      );
    }
    await batch.commit();
    debugPrint(
      '🎬 [UniversityService] Reordered videos in $folderId (dragged=$draggedVideoId).',
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}
