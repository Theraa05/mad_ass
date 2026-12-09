import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb;

import '../services/auth_service.dart';
import '../services/backend_service.dart';
import '../services/report_photo_service.dart';
import '../theme/app_theme.dart';
import '../widgets/auth_actions.dart';
import '../widgets/common.dart';

String _size(int bytes) {
  if (bytes < 1024) {
    return '$bytes B';
  }

  if (bytes < 1048576) {
    return '${(bytes / 1024).toStringAsFixed(1)} KB';
  }

  return '${(bytes / 1048576).toStringAsFixed(2)} MB';
}

class _Photo {
  const _Photo(
      this.bucket,
      this.path,
      this.bytes,
      this.createdAt,
      );

  final String bucket;
  final String path;
  final int? bytes;
  final DateTime? createdAt;

  String get name => path.split('/').last;

  String get kind => bucket == 'report-photos'
      ? 'Report attachment'
      : 'Repair completion';

  String get details => [
    if (createdAt != null)
      createdAt!.toLocal().toString().split('.').first,
    bytes == null ? 'Size unavailable' : _size(bytes!),
  ].join(' · ');
}

Future<List<_Photo>> _findPhotos(String? owner) async {
  if (owner == null) {
    throw StateError('Sign in to view your photos.');
  }

  ReportPhotoService.checkAccount(owner);

  final found = <String, _Photo>{};

  for (final bucket in [
    'report-photos',
    'repair-completion-photos',
  ]) {
    final folders = <String>[owner];
    final visited = <String>{};

    while (folders.isNotEmpty) {
      final folder = folders.removeLast();

      if (!visited.add(folder)) {
        continue;
      }

      for (var offset = 0; ; offset += 100) {
        ReportPhotoService.checkAccount(owner);

        final page = await BackendService.client.storage
            .from(bucket)
            .list(
          path: folder,
          searchOptions: sb.SearchOptions(
            limit: 100,
            offset: offset,
            sortBy: const sb.SortBy(
              column: 'name',
              order: 'asc',
            ),
          ),
        )
            .timeout(const Duration(seconds: 25));

        ReportPhotoService.checkAccount(owner);

        for (final file in page) {
          if (file.name.isEmpty ||
              file.name == '.' ||
              file.name == '..' ||
              file.name.contains('/')) {
            continue;
          }

          final path = '$folder/${file.name}';

          if (file.id == null) {
            folders.add(path);
          } else if (RegExp(
            r'\.(jpe?g|png)$',
            caseSensitive: false,
          ).hasMatch(file.name)) {
            final rawSize = file.metadata?['size'];

            found['$bucket/$path'] = _Photo(
              bucket,
              path,
              rawSize is num
                  ? rawSize.toInt()
                  : int.tryParse('$rawSize'),
              DateTime.tryParse('${file.createdAt ?? ''}'),
            );
          }
        }

        if (page.length < 100) {
          break;
        }
      }
    }
  }

  final photos = found.values.toList();

  photos.sort(
        (a, b) => (b.createdAt ?? DateTime(1970))
        .compareTo(a.createdAt ?? DateTime(1970)),
  );

  return photos;
}

String _usage(List<_Photo> photos) {
  final known = photos.where((p) => p.bytes != null).toList();

  final total = known.fold<int>(
    0,
        (sum, photo) => sum + photo.bytes!,
  );

  return '${photos.length} photos · ${_size(total)}'
      '${known.length == photos.length ? '' : ' + files with unknown size'}';
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String? _owner;

  late Future<List<_Photo>> _photos;

  int? _before;
  int? _after;

  final _cache = PaintingBinding.instance.imageCache;

  @override
  void initState() {
    super.initState();

    _owner = AuthService.current?.id;
    _photos = _findPhotos(_owner);

    AuthService.account.addListener(_accountChanged);
  }

  @override
  void dispose() {
    AuthService.account.removeListener(_accountChanged);
    super.dispose();
  }

  void _accountChanged() {
    if (!mounted || _owner == AuthService.current?.id) {
      return;
    }

    setState(() {
      _owner = AuthService.current?.id;
      _photos = _findPhotos(_owner);
      _before = null;
      _after = null;
    });
  }

  void _refresh() {
    setState(() {
      _photos = _findPhotos(_owner);
    });
  }

  Future<void> _openPhotos() async {
    _refresh();

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => _Gallery(
          owner: _owner,
          initial: _photos,
        ),
      ),
    );

    if (mounted) {
      _refresh();
    }
  }

  void _clearCache() {
    final before = _cache.currentSizeBytes;

    _cache.clear();
    _cache.clearLiveImages();

    final after = _cache.currentSizeBytes;

    setState(() {
      _before = before;
      _after = after;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          before == 0
              ? 'The temporary image cache is already empty.'
              : 'Image cache: ${_size(before)} → ${_size(after)}.',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final used = _cache.currentSizeBytes;
    final limit = _cache.maximumSizeBytes;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Settings'),
        actions: [
          IconButton(
            tooltip: 'Refresh storage usage',
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          const SectionTitle('Photo storage'),
          AppCard(
            onTap: _openPhotos,
            child: Row(
              children: [
                const IconBadge(Icons.cloud_done_outlined),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Uploaded photos',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      FutureBuilder<List<_Photo>>(
                        future: _photos,
                        builder: (context, snapshot) {
                          return Text(
                            snapshot.connectionState !=
                                ConnectionState.done
                                ? 'Checking your uploaded photos…'
                                : snapshot.hasError
                                ? 'Could not check uploads. Tap to retry.'
                                : _usage(snapshot.data!),
                            style: const TextStyle(
                              fontSize: 12,
                              color: TarumtColors.muted,
                            ),
                          );
                        },
                      ),
                      const Text(
                        'Tap to view your uploads and enlarge a photo.',
                        style: TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right),
              ],
            ),
          ),
          const SizedBox(height: 12),
          AppCard(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    IconBadge(
                      Icons.phone_android_rounded,
                      color: TarumtColors.accent,
                      background: TarumtColors.accentTint,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'Cached photos',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  '${_size(used)} · '
                      '${_cache.currentSize} cached image previews',
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: limit == 0
                      ? 0
                      : (used / limit).clamp(0.0, 1.0).toDouble(),
                ),
                const SizedBox(height: 8),
                const Text(
                  'Temporary image memory for this app session. '
                      'Images may load again when viewed. '
                      'This is not total browser or device storage.',
                  style: TextStyle(
                    fontSize: 12,
                    color: TarumtColors.muted,
                  ),
                ),
                const SizedBox(height: 14),
                OutlinedButton.icon(
                  onPressed: _clearCache,
                  icon: const Icon(Icons.delete_outline_rounded),
                  label: const Text('Clear Cached Photos'),
                ),
                if (_before != null) ...[
                  const Divider(height: 24),
                  Text(
                    'Before: ${_size(_before!)}'
                        '   →   After: ${_size(_after!)}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    'Cleared: '
                        '${_size((_before! - _after!).clamp(0, _before!).toInt())}',
                  ),
                ],
                const SizedBox(height: 8),
                const Text(
                  'Your uploaded photos, submitted reports '
                      'and drafts are kept.',
                  style: TextStyle(
                    fontSize: 12,
                    color: TarumtColors.muted,
                  ),
                ),
              ],
            ),
          ),
          if (AuthService.current != null) ...[
            const SectionTitle('Account'),
            AppCard(
              padding: EdgeInsets.zero,
              child: MenuRow(
                Icons.logout_rounded,
                'Sign out',
                onTap: () => signOutToLogin(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Gallery extends StatefulWidget {
  const _Gallery({
    required this.owner,
    required this.initial,
  });

  final String? owner;
  final Future<List<_Photo>> initial;

  @override
  State<_Gallery> createState() => _GalleryState();
}

class _GalleryState extends State<_Gallery> {
  late Future<List<_Photo>> _photos = widget.initial;

  void _reload() {
    setState(() {
      _photos = _findPhotos(widget.owner);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Uploaded photos'),
        actions: [
          IconButton(
            onPressed: _reload,
            tooltip: 'Refresh photos',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: ValueListenableBuilder<AppUser?>(
        valueListenable: AuthService.account,
        builder: (context, user, _) {
          if (user == null || user.id != widget.owner) {
            return const Center(
              child: Text('Sign in again to view your photos.'),
            );
          }

          return FutureBuilder<List<_Photo>>(
            future: _photos,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Center(
                  child: CircularProgressIndicator(),
                );
              }

              if (snapshot.hasError) {
                return Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'Could not load your uploads. '
                              'Check your connection and sign-in.',
                        ),
                        const SizedBox(height: 12),
                        FilledButton.icon(
                          onPressed: _reload,
                          icon: const Icon(Icons.refresh),
                          label: const Text('Retry loading photos'),
                        ),
                      ],
                    ),
                  ),
                );
              }

              final photos = snapshot.data!;

              if (photos.isEmpty) {
                return const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: Text(
                      'No uploaded photos for this account yet. '
                          'Photos attached to a submitted report '
                          'or repair will appear here.',
                    ),
                  ),
                );
              }

              return Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Text(_usage(photos)),
                  ),
                  Expanded(
                    child: GridView.builder(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
                      gridDelegate:
                      const SliverGridDelegateWithMaxCrossAxisExtent(
                        maxCrossAxisExtent: 360,
                        mainAxisExtent: 290,
                        crossAxisSpacing: 12,
                        mainAxisSpacing: 12,
                      ),
                      itemCount: photos.length,
                      itemBuilder: (context, index) {
                        return _PhotoTile(
                          key: ValueKey(
                            '${photos[index].bucket}/${photos[index].path}',
                          ),
                          photo: photos[index],
                          owner: widget.owner!,
                        );
                      },
                    ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _PhotoTile extends StatefulWidget {
  const _PhotoTile({
    super.key,
    required this.photo,
    required this.owner,
  });

  final _Photo photo;
  final String owner;

  @override
  State<_PhotoTile> createState() => _PhotoTileState();
}

class _PhotoTileState extends State<_PhotoTile> {
  late Future<Uint8List> _bytes = _download();

  Future<Uint8List> _download() async {
    ReportPhotoService.checkAccount(widget.owner);

    final bytes = await BackendService.client.storage
        .from(widget.photo.bucket)
        .download(widget.photo.path)
        .timeout(const Duration(seconds: 30));

    ReportPhotoService.checkAccount(widget.owner);

    return bytes;
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.data;

        return Card(
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: bytes == null
                ? null
                : () => Navigator.of(context).push<void>(
              MaterialPageRoute<void>(
                builder: (_) => _PhotoViewer(
                  owner: widget.owner,
                  photo: widget.photo,
                  bytes: bytes,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SizedBox(
                    width: double.infinity,
                    child: snapshot.connectionState !=
                        ConnectionState.done
                        ? const Center(
                      child: CircularProgressIndicator(),
                    )
                        : bytes == null || snapshot.hasError
                        ? Center(
                      child: TextButton.icon(
                        onPressed: () {
                          setState(() {
                            _bytes = _download();
                          });
                        },
                        icon: const Icon(Icons.refresh),
                        label: const Text('Retry photo'),
                      ),
                    )
                        : Image.memory(
                      bytes,
                      fit: BoxFit.contain,
                      cacheWidth: 600,
                      errorBuilder: (_, error, stack) {
                        return const Center(
                          child: Text(
                            'This image cannot be displayed.',
                          ),
                        );
                      },
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.photo.kind,
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        widget.photo.details,
                        style: const TextStyle(fontSize: 11),
                      ),
                      Text(
                        widget.photo.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: TarumtColors.muted,
                        ),
                      ),
                      const Text(
                        'Tap to enlarge',
                        style: TextStyle(fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _PhotoViewer extends StatefulWidget {
  const _PhotoViewer({
    required this.owner,
    required this.photo,
    required this.bytes,
  });

  final String owner;
  final _Photo photo;
  final Uint8List bytes;

  @override
  State<_PhotoViewer> createState() => _PhotoViewerState();
}

class _PhotoViewerState extends State<_PhotoViewer> {
  final _zoom = TransformationController();

  @override
  void dispose() {
    _zoom.dispose();
    super.dispose();
  }

  void _scale(double factor) {
    final scale = (_zoom.value.getMaxScaleOnAxis() * factor)
        .clamp(1.0, 5.0)
        .toDouble();

    _zoom.value = Matrix4.diagonal3Values(scale, scale, 1);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.photo.kind),
        actions: [
          IconButton(
            onPressed: () => _scale(1 / 1.5),
            tooltip: 'Zoom out',
            icon: const Icon(Icons.zoom_out),
          ),
          IconButton(
            onPressed: () => _scale(1.5),
            tooltip: 'Zoom in',
            icon: const Icon(Icons.zoom_in),
          ),
          IconButton(
            onPressed: () {
              _zoom.value = Matrix4.identity();
            },
            tooltip: 'Reset zoom',
            icon: const Icon(Icons.fit_screen),
          ),
        ],
      ),
      body: ValueListenableBuilder<AppUser?>(
        valueListenable: AuthService.account,
        builder: (context, user, _) {
          if (user?.id != widget.owner) {
            return const Center(
              child: Text('Sign in again to view this photo.'),
            );
          }

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(12),
                child: Text(widget.photo.details),
              ),
              Expanded(
                child: InteractiveViewer(
                  transformationController: _zoom,
                  minScale: 1,
                  maxScale: 5,
                  trackpadScrollCausesScale: true,
                  child: SizedBox.expand(
                    child: Image.memory(
                      widget.bytes,
                      fit: BoxFit.contain,
                      errorBuilder: (_, error, stack) {
                        return const Center(
                          child: Text(
                            'This image cannot be displayed.',
                          ),
                        );
                      },
                    ),
                  ),
                ),
              ),
              const Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'Use + / − or pinch to zoom. Drag to move.',
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}