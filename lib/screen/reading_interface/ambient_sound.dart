import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:novelux/config/api_service.dart';
import 'package:novelux/config/app_alerts.dart';
import 'package:novelux/config/app_style.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A background sound: from the admin-managed library, or one the reader
/// added from their phone ([filePath] set, negative [id]).
class AmbientSound {
  final int id;
  final String title;
  final String icon;
  final String url;
  final String? filePath;

  const AmbientSound({
    required this.id,
    required this.title,
    required this.icon,
    required this.url,
    this.filePath,
  });

  bool get isMine => filePath != null;

  factory AmbientSound.fromJson(Map m) => AmbientSound(
    id: (m['id'] as num).toInt(),
    title: m['title']?.toString() ?? '',
    icon: m['icon']?.toString() ?? '',
    url: m['url']?.toString() ?? '',
  );
}

class AmbientSoundCategory {
  final int id;
  final String name;
  final String icon;
  final List<AmbientSound> sounds;

  const AmbientSoundCategory({
    required this.id,
    required this.name,
    required this.icon,
    required this.sounds,
  });

  factory AmbientSoundCategory.fromJson(Map m) => AmbientSoundCategory(
    id: (m['id'] as num).toInt(),
    name: m['name']?.toString() ?? '',
    icon: m['icon']?.toString() ?? '',
    sounds: [
      for (final s in (m['sounds'] as List? ?? const []))
        if (s is Map) AmbientSound.fromJson(s),
    ],
  );
}

/// Plays one looping background sound while the reader reads. Lives as long
/// as the reading screen (it's deleted there, which stops the sound).
class AmbientSoundController extends GetxController {
  final AudioPlayer _player = AudioPlayer();

  final RxList<AmbientSoundCategory> categories = <AmbientSoundCategory>[].obs;
  final RxBool loadingLibrary = false.obs;
  final RxString libraryError = ''.obs;
  final Rxn<AmbientSound> current = Rxn<AmbientSound>();
  final RxBool isPlaying = false.obs;
  final RxBool isBuffering = false.obs;
  final RxDouble volume = 0.5.obs;

  /// The reader's own sounds. They stay on this phone (copied into the app's
  /// storage), are never uploaded, and work offline.
  final RxList<AmbientSound> mine = <AmbientSound>[].obs;
  final RxBool addingMine = false.obs;
  static const _kMine = 'ambient_my_sounds';
  static const _maxMineMb = 50;

  StreamSubscription<PlayerState>? _stateSub;

  @override
  void onInit() {
    super.onInit();
    _player.setLoopMode(LoopMode.one);
    _stateSub = _player.playerStateStream.listen((st) {
      isPlaying.value = st.playing;
      isBuffering.value =
          st.processingState == ProcessingState.loading ||
          st.processingState == ProcessingState.buffering;
    });
    SharedPreferences.getInstance().then((p) {
      final v = p.getDouble('ambient_volume');
      if (v != null) {
        volume.value = v.clamp(0.0, 1.0);
        _player.setVolume(volume.value);
      }
    }).catchError((_) {});
    _player.setVolume(volume.value);
    _loadMine();
  }

  @override
  void onClose() {
    _stateSub?.cancel();
    _player.dispose();
    super.onClose();
  }

  /// Fetches the library. Called when the sound screen opens, not before.
  Future<void> loadLibrary({bool force = false}) async {
    if (loadingLibrary.value) return;
    if (categories.isNotEmpty && !force) return;
    loadingLibrary.value = true;
    libraryError.value = '';
    final res = await ApiService.getAmbientSounds();
    loadingLibrary.value = false;
    if (res['success'] == true) {
      final list = (res['data']?['categories'] as List?) ?? const [];
      categories.assignAll([
        for (final c in list)
          if (c is Map) AmbientSoundCategory.fromJson(c),
      ]);
    } else {
      libraryError.value =
          res['error']?.toString() ?? 'Could not load sounds.';
    }
  }

  Future<void> play(AmbientSound sound) async {
    if (current.value?.id == sound.id) {
      return isPlaying.value ? pause() : resume();
    }
    current.value = sound;
    try {
      AudioSource source;
      if (sound.isMine) {
        source = AudioSource.file(sound.filePath!);
      } else {
        // Cache to disk so the loop doesn't re-download the file every pass
        try {
          source = LockCachingAudioSource(Uri.parse(sound.url));
        } catch (_) {
          source = AudioSource.uri(Uri.parse(sound.url));
        }
      }
      await _player.setAudioSource(source);
      await _player.setLoopMode(LoopMode.one);
      _player.play();
      if (!sound.isMine) ApiService.ambientSoundPlayed(sound.id);
    } catch (_) {
      current.value = null;
      AppAlert.error(
        sound.isMine
            ? 'Could not play "${sound.title}". The file may be damaged or in a format this phone can\'t play.'
            : 'Could not play "${sound.title}". Check your connection.',
      );
    }
  }

  // ── The reader's own sounds ────────────────────────────────────────────────

  Future<Directory> _mineDir() async {
    final dir = Directory('${(await getApplicationDocumentsDirectory()).path}/ambient_sounds');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Saved as file names only: the app's folder path can change between
  /// installs/updates on iOS.
  Future<void> _loadMine() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_kMine);
      if (raw == null) return;
      final dir = await _mineDir();
      mine.assignAll([
        for (final m in (jsonDecode(raw) as List).whereType<Map>())
          if (File('${dir.path}/${m['file']}').existsSync())
            AmbientSound(
              id: (m['id'] as num).toInt(),
              title: m['title']?.toString() ?? 'My sound',
              icon: '🎵',
              url: '',
              filePath: '${dir.path}/${m['file']}',
            ),
      ]);
    } catch (_) {}
  }

  Future<void> _saveMine() async {
    final list = [
      for (final s in mine) {'id': s.id, 'title': s.title, 'file': s.filePath!.split('/').last},
    ];
    await (await SharedPreferences.getInstance()).setString(_kMine, jsonEncode(list));
  }

  /// Pick an audio file from the phone, keep a copy, and start playing it.
  Future<void> addMine() async {
    if (addingMine.value) return;
    FilePickerResult? picked;
    try {
      // Custom extensions open the Files app on iOS (FileType.audio would open
      // the Apple Music library, which needs extra permissions)
      picked = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['mp3', 'm4a', 'aac', 'wav', 'ogg', 'oga', 'opus', 'flac'],
      );
    } catch (_) {
      try {
        picked = await FilePicker.pickFiles(type: FileType.any);
      } catch (_) {
        AppAlert.error('Could not open your files.');
        return;
      }
    }
    final file = picked?.files.firstOrNull;
    if (file == null || file.path == null) return;
    if (file.size > _maxMineMb * 1024 * 1024) {
      AppAlert.error('That file is over $_maxMineMb MB. Please choose a shorter sound.');
      return;
    }
    addingMine.value = true;
    try {
      final id = -DateTime.now().millisecondsSinceEpoch;
      final ext = file.name.contains('.') ? file.name.split('.').last.toLowerCase() : 'mp3';
      final dest = '${(await _mineDir()).path}/${-id}.$ext';
      await File(file.path!).copy(dest);
      var title = file.name.contains('.') ? file.name.substring(0, file.name.lastIndexOf('.')) : file.name;
      title = title.replaceAll(RegExp(r'[_-]+'), ' ').trim();
      if (title.length > 40) title = title.substring(0, 40).trim();
      final sound = AmbientSound(id: id, title: title.isEmpty ? 'My sound' : title, icon: '🎵', url: '', filePath: dest);
      mine.insert(0, sound);
      await _saveMine();
      // Clean up the picker's temporary copy
      if (Platform.isAndroid) File(file.path!).delete().catchError((_) => File(file.path!));
      await play(sound);
    } catch (_) {
      AppAlert.error('Could not add "${file.name}".');
    } finally {
      addingMine.value = false;
    }
  }

  Future<void> removeMine(AmbientSound sound) async {
    if (current.value?.id == sound.id) await stop();
    mine.removeWhere((s) => s.id == sound.id);
    await _saveMine();
    try {
      await File(sound.filePath!).delete();
    } catch (_) {}
  }

  Future<void> pause() => _player.pause();
  Future<void> resume() async {
    if (current.value != null) _player.play();
  }

  Future<void> stop() async {
    await _player.stop();
    current.value = null;
  }

  void setVolume(double v) {
    volume.value = v.clamp(0.0, 1.0);
    _player.setVolume(volume.value);
  }

  void saveVolume() {
    SharedPreferences.getInstance()
        .then((p) => p.setDouble('ambient_volume', volume.value))
        .catchError((_) => false);
  }
}

/// Opens the sound library over the reader.
Future<void> showAmbientSoundLibrary({required Color background}) {
  final ctrl =
      Get.isRegistered<AmbientSoundController>()
          ? Get.find<AmbientSoundController>()
          : Get.put(AmbientSoundController());
  ctrl.loadLibrary();
  return Get.bottomSheet(
    _AmbientSoundSheet(ctrl: ctrl, background: background),
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
  );
}

class _AmbientSoundSheet extends StatefulWidget {
  final AmbientSoundController ctrl;
  final Color background;
  const _AmbientSoundSheet({required this.ctrl, required this.background});

  @override
  State<_AmbientSoundSheet> createState() => _AmbientSoundSheetState();
}

class _AmbientSoundSheetState extends State<_AmbientSoundSheet> {

  AmbientSoundController get ctrl => widget.ctrl;

  // Open on the library; the reader's own sounds are one tap away
  int _selected = 1;

  static const _gridDelegate = SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: 3,
    mainAxisSpacing: 10,
    crossAxisSpacing: 10,
    childAspectRatio: 1,
  );

  Widget _libraryBody(int index, Color fg, Color muted, Color card) {
    if (ctrl.categories.isEmpty) {
      if (ctrl.loadingLibrary.value) {
        return const Padding(
          padding: EdgeInsets.all(40),
          child: Center(child: CircularProgressIndicator(color: depperBlue)),
        );
      }
      return Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              ctrl.libraryError.value.isNotEmpty ? ctrl.libraryError.value : 'No sounds yet — check back soon.',
              textAlign: TextAlign.center,
              style: TextStyle(color: muted),
            ),
            if (ctrl.libraryError.value.isNotEmpty)
              TextButton(
                onPressed: () => ctrl.loadLibrary(force: true),
                child: const Text('Try again'),
              ),
          ],
        ),
      );
    }
    final cat = ctrl.categories[index.clamp(0, ctrl.categories.length - 1)];
    return GridView.builder(
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      gridDelegate: _gridDelegate,
      itemCount: cat.sounds.length,
      itemBuilder: (_, i) => _tile(cat.sounds[i], cat.icon, fg, muted, card),
    );
  }

  Widget _mineGrid(Color fg, Color muted, Color card) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: GridView.builder(
            shrinkWrap: true,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            gridDelegate: _gridDelegate,
            itemCount: ctrl.mine.length + 1,
            itemBuilder: (_, i) {
              if (i == 0) return _addTile(fg, muted);
              final s = ctrl.mine[i - 1];
              return Stack(
                children: [
                  Positioned.fill(child: _tile(s, '🎵', fg, muted, card)),
                  Positioned(
                    top: 2,
                    right: 2,
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      iconSize: 16,
                      tooltip: 'Remove',
                      icon: Icon(Icons.close_rounded, color: muted),
                      onPressed: () => _confirmRemove(s),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 0),
          child: Text(
            'Add rain, music or any sound you love. Your sounds stay on this phone.',
            textAlign: TextAlign.center,
            style: TextStyle(color: muted, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _addTile(Color fg, Color muted) {
    return Obx(
      () => InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: ctrl.addingMine.value ? null : ctrl.addMine,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: depperBlue.withValues(alpha: 0.6), width: 1.5),
          ),
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (ctrl.addingMine.value)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2, color: depperBlue),
                )
              else
                const Icon(Icons.add_rounded, color: depperBlue, size: 28),
              const SizedBox(height: 6),
              Text(
                ctrl.addingMine.value ? 'Adding…' : 'Add a sound',
                textAlign: TextAlign.center,
                style: const TextStyle(color: depperBlue, fontSize: 12, fontWeight: FontWeight.w600),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _confirmRemove(AmbientSound s) async {
    final ok = await Get.dialog<bool>(
      AlertDialog(
        title: const Text('Remove sound?'),
        content: Text('"${s.title}" will be removed from your sounds.'),
        actions: [
          TextButton(onPressed: () => Get.back(result: false), child: const Text('Cancel')),
          TextButton(onPressed: () => Get.back(result: true), child: const Text('Remove')),
        ],
      ),
    );
    if (ok == true) await ctrl.removeMine(s);
  }

  Widget _tile(AmbientSound s, String fallbackIcon, Color fg, Color muted, Color card) {
    return Obx(() {
      final active = ctrl.current.value?.id == s.id;
      final playing = active && ctrl.isPlaying.value;
      return InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => ctrl.play(s),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          decoration: BoxDecoration(
            color: active ? depperBlue.withValues(alpha: 0.15) : card,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: active ? depperBlue : Colors.transparent, width: 1.5),
          ),
          padding: const EdgeInsets.all(8),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Text(
                s.icon.isNotEmpty ? s.icon : (fallbackIcon.isNotEmpty ? fallbackIcon : '🎵'),
                style: const TextStyle(fontSize: 26),
              ),
              const SizedBox(height: 6),
              Text(
                s.title,
                maxLines: 2,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 4),
              if (active && ctrl.isBuffering.value)
                const SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(strokeWidth: 2, color: depperBlue),
                )
              else
                Icon(
                  playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                  size: 16,
                  color: active ? depperBlue : muted,
                ),
            ],
          ),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final dark = widget.background.computeLuminance() < 0.4;
    final fg = dark ? Colors.white : const Color(0xFF1F1F1F);
    final muted = dark ? Colors.white60 : Colors.black54;
    final card = dark
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.05);

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.8,
      ),
      decoration: BoxDecoration(
        color: widget.background,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(18)),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 40,
              height: 4,
              margin: const EdgeInsets.only(top: 10, bottom: 12),
              decoration: BoxDecoration(
                color: Colors.grey[600],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Row(
                children: [
                  Icon(LucideIcons.headphones, color: depperBlue, size: 20),
                  const SizedBox(width: 8),
                  Text(
                    'Background sounds',
                    style: TextStyle(
                      color: fg,
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  Obx(
                    () =>
                        ctrl.current.value == null
                            ? const SizedBox.shrink()
                            : TextButton.icon(
                              onPressed: ctrl.stop,
                              icon: const Icon(Icons.stop_rounded, size: 18),
                              label: const Text('Stop'),
                              style: TextButton.styleFrom(
                                foregroundColor: depperBlue,
                              ),
                            ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: Obx(() {
                // Tab 0 is the reader's own sounds; the library follows (one
                // placeholder tab while it loads or if it can't, so the
                // reader's own sounds still work offline)
                final cats = ctrl.categories;
                final count = (cats.isEmpty ? 1 : cats.length) + 1;
                final sel = _selected.clamp(0, count - 1);
                return Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 44,
                      child: ListView.separated(
                        scrollDirection: Axis.horizontal,
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        itemCount: count,
                        separatorBuilder: (_, __) => const SizedBox(width: 8),
                        itemBuilder: (_, i) {
                          final on = i == sel;
                          final String label;
                          if (i == 0) {
                            label = '🎧 My sounds';
                          } else if (cats.isEmpty) {
                            label = 'Sounds';
                          } else {
                            final c = cats[i - 1];
                            label = '${c.icon.isNotEmpty ? '${c.icon} ' : ''}${c.name}';
                          }
                          return ChoiceChip(
                            label: Text(label),
                            selected: on,
                            onSelected: (_) => setState(() => _selected = i),
                            selectedColor: depperBlue,
                            backgroundColor: card,
                            labelStyle: TextStyle(
                              color: on ? Colors.white : fg,
                              fontSize: 13,
                            ),
                            side: BorderSide.none,
                            showCheckmark: false,
                          );
                        },
                      ),
                    ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: sel == 0
                          ? _mineGrid(fg, muted, card)
                          : _libraryBody(sel - 1, fg, muted, card),
                    ),
                  ],
                );
              }),
            ),
            // Volume
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
              child: Row(
                children: [
                  Icon(Icons.volume_down_rounded, color: muted, size: 20),
                  Expanded(
                    child: Obx(
                      () => Slider(
                        value: ctrl.volume.value,
                        onChanged: ctrl.setVolume,
                        onChangeEnd: (_) => ctrl.saveVolume(),
                        activeColor: depperBlue,
                        inactiveColor: Colors.grey[700],
                      ),
                    ),
                  ),
                  Icon(Icons.volume_up_rounded, color: muted, size: 20),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
