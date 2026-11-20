// Domain types — deliberately smaller mirrors of the Flutter models in
// lib/models/, carrying only the fields this site renders.

/// lib/models/app_user.dart (the fields the library needs)
export interface AppUser {
  uid: string;
  username: string;
  displayName: string;
  universityId: string;
}

/// lib/models/university_folder.dart
export interface Folder {
  id: string;
  name: string;
  sortOrder: number;
}

/// lib/models/university_file.dart — fileHash included because the app's
/// annotations live under `sync_sessions/*/annotations/{fileHash}`, so the
/// hash is how this site finds a file's notes and drawings.
export interface LibraryFile {
  id: string;
  folderId: string;
  name: string;
  fileHash: string;
  storagePath: string;
  sizeBytes: number;
  totalPages: number | null;
  sortOrder: number;
  uploadedAt: Date;
}

/// lib/models/university_video.dart
export interface LibraryVideo {
  id: string;
  title: string;
  videoId: string;
  videoUrl: string;
  sortOrder: number;
}
