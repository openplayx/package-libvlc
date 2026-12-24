import 'dart:async';
import 'dart:io';

import 'cdda.dart';
import 'media_input_error.dart';
export 'media_input_error.dart';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:vlc_player/vlc_player.dart';

import 'read_speed.dart';

/// Reported from decoded colour metadata and the active display layer.
@immutable
class PlayerVideoOutput {
  const PlayerVideoOutput({
    this.source = 'unknown',
    this.hdr = false,
    this.renderer = 'unknown',
    this.headroom = 1,
    this.dynamicMetadata = false,
    this.edrReady = false,
    this.fallbackReason,
  });
  final String source;
  final bool hdr;
  final String renderer;
  final double headroom;
  final bool dynamicMetadata;
  final bool edrReady;
  final String? fallbackReason;
}

enum PlaybackStatus { idle, opening, playing, paused, ended, error }

@immutable
class PlayerAudioTrack {
  const PlayerAudioTrack({
    required this.id,
    required this.name,
    this.language,
    this.format,
  });
  final int id;
  final String name;
  final String? language;

  /// Codec and channels ("AC-3 5.1"), where the media is known to tell its
  /// tracks apart by them, as DVDs do.
  final String? format;
}

@immutable
class PlayerSubtitleTrack {
  const PlayerSubtitleTrack({
    required this.id,
    required this.name,
    this.language,
    this.isDefault,
    this.isForced,
    this.isSelected,
  });
  final int id;
  final String name;
  final String? language;

  /// The container's default and forced flags; null when the engine cannot
  /// report them.
  final bool? isDefault;
  final bool? isForced;

  /// Whether the engine shows this track now; null when it cannot tell.
  final bool? isSelected;
}

@immutable
class PlayerSnapshot {
  const PlayerSnapshot({
    this.status = PlaybackStatus.idle,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.canSeek = false,
    this.videoSize,
    this.isBuffering = false,
    this.speed = 1,
    this.volume = 100,
    this.readSpeedMBps,
    this.videoOutput = const PlayerVideoOutput(),
  });
  final PlayerVideoOutput videoOutput;
  final PlaybackStatus status;
  final Duration position;
  final Duration duration;
  final bool canSeek;
  final Size? videoSize;
  final bool isBuffering;
  final double speed;
  final int volume;

  /// Input read speed in decimal MB/s; null until measurable or if unsupported.
  final double? readSpeedMBps;
}

/// One elementary stream of the current media, as far as VLC could discover.
@immutable
class PlayerTrackInfo {
  const PlayerTrackInfo({
    required this.type,
    this.codec,
    this.language,
    this.bitrate,
    this.width,
    this.height,
    this.channels,
    this.sampleRate,
  });

  /// `video`, `audio`, `subtitle` or `unknown`.
  final String type;
  final String? codec, language;
  final int? bitrate, width, height, channels, sampleRate;
}

@immutable
class PlayerMediaInfo {
  const PlayerMediaInfo({this.title, this.tracks = const []});
  final String? title;
  final List<PlayerTrackInfo> tracks;
}

/// Decoder and input counters of the current media. Bitrates are kbit/s.
@immutable
class PlayerStats {
  const PlayerStats({
    this.inputKbps = 0,
    this.demuxKbps = 0,
    this.readBytes = 0,
    this.decodedVideo = 0,
    this.decodedAudio = 0,
    this.displayedPictures = 0,
    this.lostPictures = 0,
    this.playedAudioBuffers = 0,
    this.lostAudioBuffers = 0,
    this.hardwareDecoding,
    this.hardwareDecoder,
    this.softwareDecodingReason,
  });

  /// Actual active video decoding mode; null when unavailable or no video.
  /// This must not be inferred from the requested hardware acceleration setting.
  final bool? hardwareDecoding;

  /// Active hardware API, e.g. `videotoolbox-copy`; null for software/unknown.
  final String? hardwareDecoder;

  /// Why the video is decoded in software, as a fixed label such as
  /// `codec_not_allowed`; null for hardware decoding or when not known.
  final String? softwareDecodingReason;
  final double inputKbps, demuxKbps;
  final int readBytes,
      decodedVideo,
      decodedAudio,
      displayedPictures,
      lostPictures,
      playedAudioBuffers,
      lostAudioBuffers;
}

/// Where a part of the media begins.
@immutable
class PlayerChapter {
  const PlayerChapter(this.start, [this.name]);
  final Duration start;

  /// Null when the media does not name it.
  final String? name;
}

/// One title of a disc: the film, an extra, an episode or the menu.
@immutable
class PlayerDiscTitle {
  const PlayerDiscTitle({
    required this.id,
    this.name,
    this.duration = Duration.zero,
    this.isMenu = false,
  });
  final int id;
  final String? name;
  final Duration duration;
  final bool isMenu;
}

@immutable
class PlayerDiscState {
  const PlayerDiscState({
    required this.titles,
    this.current,
    this.menuActive = false,
  });
  final List<PlayerDiscTitle> titles;

  /// [PlayerDiscTitle.id] of the playing title; null when not known.
  final int? current;

  /// Whether a menu is on screen that takes [PlayerDiscAction]s.
  final bool menuActive;
}

enum PlayerDiscAction { up, down, left, right, select }

enum PlayerDeinterlace {
  /// Only video marked as interlaced.
  auto,
  on,
  off,
}

/// Picture enhancement of SDR video.
enum PlayerEnhancement {
  off,

  /// Better scaling, debanding and light sharpening.
  standard,

  /// [standard] with FSR upscaling, for films and series.
  movie,

  /// [standard] with Anime4K, for animation.
  anime,
}

/// Application-facing contract; native VLC types stay inside this package.
abstract class PlayerBackend extends ValueNotifier<PlayerSnapshot> {
  PlayerBackend() : super(const PlayerSnapshot());

  /// Completes when the native engine has released its resources.
  Future<void> close() async {
    dispose();
  }

  Future<void> open(Uri uri);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration position);
  Future<void> setSpeed(double speed);
  Future<void> setVolume(int volume);
  Future<List<PlayerAudioTrack>> getAudioTracks();
  Future<void> setAudioTrack(int id);

  /// Embedded and auto-detected subtitle tracks, without a "disabled" entry.
  Future<List<PlayerSubtitleTrack>> getSubtitleTracks();
  Future<void> setSubtitleTrack(int id);
  Future<void> disableSubtitle();

  /// Whether [addExternalSubtitle] works in this backend/session.
  bool get supportsExternalSubtitles => false;

  /// Adds a subtitle file (e.g. a saved recognised subtitle) to the current
  /// media and selects it. It then also appears in [getSubtitleTracks].
  Future<void> addExternalSubtitle(Uri file) =>
      Future.error(UnsupportedError('external subtitles'));

  /// Whether audio/subtitle delays, snapshots and media details work.
  bool get supportsDelays => false;
  bool get supportsSnapshot => false;
  bool get supportsMediaInfo => false;

  /// Positive values play the audio (or show subtitles) later.
  Future<void> setAudioDelay(Duration delay) =>
      Future.error(UnsupportedError('audio delay'));
  Future<void> setSubtitleDelay(Duration delay) =>
      Future.error(UnsupportedError('subtitle delay'));

  /// Whether [setSubtitleScale] resizes the subtitles.
  bool get supportsSubtitleScale => false;

  /// Multiplies the subtitle size; 1 is the engine's normal size. Kept for
  /// later media too. A no-op where [supportsSubtitleScale] is false.
  Future<void> setSubtitleScale(double scale) async {}

  /// Chapters of what plays, in a disc those of the current title.
  Future<List<PlayerChapter>> getChapters() async => const [];

  /// Titles and menu of the playing disc; null when no disc is playing.
  Future<PlayerDiscState?> getDiscState() async => null;

  /// Plays a title of [getDiscState]; the menu is one of them.
  Future<void> setDiscTitle(int id) =>
      Future.error(UnsupportedError('disc titles'));

  /// Moves the selection of the disc menu on screen, or activates it.
  Future<void> sendDiscAction(PlayerDiscAction action) =>
      Future.error(UnsupportedError('disc menu'));

  /// Whether [sendDiscPointer] works in this backend/session.
  bool get supportsDiscPointer => false;

  /// Points at the disc menu, and activates the button there with [click].
  /// [position] is in 0..1 of the video picture, without black bars.
  Future<void> sendDiscPointer(Offset position, {bool click = false}) =>
      Future.error(UnsupportedError('disc pointer'));

  bool get supportsDeinterlace => false;

  /// Kept for later media too. A no-op without [supportsDeinterlace].
  Future<void> setDeinterlace(PlayerDeinterlace mode) async {}

  bool get supportsEnhancement => false;

  /// What the current video gets: less than what was chosen for HDR video
  /// and where the device is too slow for it.
  PlayerEnhancement get activeEnhancement => PlayerEnhancement.off;

  /// Kept for later media too. A no-op without [supportsEnhancement].
  Future<void> setEnhancement(PlayerEnhancement mode) async {}

  bool get supportsHighlights => false;

  /// Whether the current video gets it: HDR video keeps its own highlights.
  bool get activeHighlights => false;

  /// Shows the highlights of SDR video brighter than its white, on displays
  /// that can. Kept for later media too. A no-op without [supportsHighlights].
  Future<void> setHighlights(bool enabled) async {}

  /// PNG bytes of the current video frame.
  Future<Uint8List> takeSnapshot() =>
      Future.error(UnsupportedError('snapshot'));
  Future<PlayerMediaInfo> getMediaInfo() =>
      Future.error(UnsupportedError('media info'));

  /// Null while no statistics are available for the current media.
  Future<PlayerStats?> getStats() => Future.error(UnsupportedError('stats'));
  Widget buildVideo();

  /// iOS sample-buffer PiP needs the current native video output. Other
  /// platforms put the existing player window/activity into PiP instead.
  bool get supportsPictureInPictureOutput => false;
  Future<int?> pictureInPictureHandle() async => null;
}

/// Decoding mode and hardware API from the video decoder [module] libVLC
/// loaded and, for its FFmpeg module, the [acceleration] that module uses.
/// Unknown (null) where the platform's libVLC binding has no log access.
@visibleForTesting
(bool?, String?) vlcDecoding(String? module, String? acceleration) {
  if (module == null || module.isEmpty) return (null, null);
  final name = RegExp('videotoolbox|mediacodec|nvdec|omxil|mmal')
      .stringMatch(module.toLowerCase());
  if (name != null) return (true, name);
  if (acceleration == null || acceleration.isEmpty) return (false, null);
  final api = acceleration.toLowerCase().replaceAll(RegExp('[^a-z0-9]'), '');
  return (
    true,
    RegExp('vaapi|vdpau|d3d11|dxva|d3d9|nvdec').stringMatch(api) ?? 'other',
  );
}

/// The chapters libVLC lists for a title.
@visibleForTesting
List<PlayerChapter> vlcChapters(
  List<({Duration start, String? name})> chapters,
) {
  // A DVD's menu lists its submenus as chapters, all without a time.
  if (chapters.length > 1 &&
      chapters.every((chapter) => chapter.start == Duration.zero)) {
    return const [];
  }
  return [
    for (final chapter in chapters)
      PlayerChapter(
        // libVLC cuts off fractions of a millisecond. On a DVD such a time is
        // still in the chapter before, and seeking there plays all of it.
        chapter.start == Duration.zero
            ? Duration.zero
            : chapter.start + const Duration(milliseconds: 1),
        // It also indents the names of Matroska chapters by their depth.
        switch (chapter.name?.trim()) {
          '' => null,
          final name => name,
        },
      ),
  ];
}

class LibVlcBackend extends PlayerBackend {
  /// [extraOptions] are appended to the libVLC instance options; tests use
  /// them, e.g. to write decoded audio to a file (`--aout=afile`).
  LibVlcBackend({List<String> extraOptions = const []})
    : _controller = VlcPlayerController(
        // VLCKit defaults to pausing at EOF; request an actual ended event.
        options: ['--ignore-config', '--no-play-and-pause', ...extraOptions],
      ) {
    if (kIsWeb) {
      throw UnsupportedError('OpenPlayX 暂不支持 Web 播放。');
    }
    _controller.addListener(_onValue);
    _statsTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      unawaited(_sampleReadSpeed());
    });
  }
  final VlcPlayerController _controller;
  bool _disposed = false;
  bool _hasStarted = false;
  bool _ended = false;

  /// Last explicit playing/paused state. VLCKit reports buffering during
  /// seeks; a seek while paused must stay paused, or the UI would show
  /// "playing" and keep sending pause.
  PlaybackStatus _lastActive = PlaybackStatus.playing;
  PlaybackStatus? _subtitlePlaybackStatus;
  Uri? _source;
  late final Timer _statsTimer;
  final _statsClock = Stopwatch()..start();
  final _readSpeedMeter = ReadSpeedMeter();
  bool _statsBusy = false;
  int _session = 0;
  double? _readSpeedMBps;

  Future<void> _sampleReadSpeed() async {
    if (_disposed ||
        _statsBusy ||
        !_controller.isAttached ||
        ![
          PlaybackStatus.opening,
          PlaybackStatus.playing,
          PlaybackStatus.paused,
        ].contains(value.status)) {
      return;
    }
    final session = _session;
    _statsBusy = true;
    try {
      final stats = await _controller.getMediaStats();
      if (_disposed || session != _session) return;
      if (stats.isAvailable) {
        _readSpeedMBps = _readSpeedMeter.sample(
          stats.readBytes,
          _statsClock.elapsed,
        );
      } else {
        _readSpeedMeter.reset();
        _readSpeedMBps = null;
      }
      _onValue();
    } catch (_) {
      // Optional statistics must never interrupt playback.
      if (!_disposed && session == _session) {
        _readSpeedMeter.reset();
        _readSpeedMBps = null;
        _onValue();
      }
    } finally {
      _statsBusy = false;
    }
  }

  /// Web playback is intentionally unsupported. A future Web implementation
  /// needs a separate backend/service design to align with native capabilities.
  static bool get isSupported =>
      !kIsWeb &&
      switch (defaultTargetPlatform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS ||
        TargetPlatform.windows ||
        TargetPlatform.linux => true,
        _ => false,
      };

  void _onValue() {
    final native = _controller.value;
    if (native.state == VlcPlaybackState.playing) {
      _hasStarted = true;
      _lastActive = PlaybackStatus.playing;
    } else if (native.state == VlcPlaybackState.paused) {
      _lastActive = PlaybackStatus.paused;
    }
    if (native.state == VlcPlaybackState.ended) _ended = true;
    if (_subtitlePlaybackStatus != null) {
      if (native.state == VlcPlaybackState.playing) {
        _subtitlePlaybackStatus = PlaybackStatus.playing;
      } else if (native.state == VlcPlaybackState.paused) {
        _subtitlePlaybackStatus = PlaybackStatus.paused;
      } else if (native.state == VlcPlaybackState.stopped ||
          native.state == VlcPlaybackState.error ||
          native.state == VlcPlaybackState.ended) {
        _subtitlePlaybackStatus = null;
      }
    }
    if ([
      VlcPlaybackState.idle,
      VlcPlaybackState.stopped,
      VlcPlaybackState.ended,
      VlcPlaybackState.error,
    ].contains(native.state)) {
      _readSpeedMeter.reset();
      _readSpeedMBps = null;
    }
    value = PlayerSnapshot(
      status: switch (native.state) {
        // VLCKit reports ESAdded after adding an external subtitle; vlc_player
        // maps that unknown enum to idle even while playback time advances.
        // Preserve the active state for that subtitle load only. Explicit
        // stop, pause, end and error events still take precedence.
        VlcPlaybackState.idle =>
          _ended
              ? PlaybackStatus.ended
              : _subtitlePlaybackStatus ?? PlaybackStatus.idle,
        VlcPlaybackState.stopped =>
          _ended ? PlaybackStatus.ended : PlaybackStatus.idle,
        VlcPlaybackState.opening => PlaybackStatus.opening,
        // VLCKit may keep reporting buffering while time and video advance.
        // Buffering belongs to an active session and must not disable pause.
        VlcPlaybackState.buffering =>
          _hasStarted ? _lastActive : PlaybackStatus.opening,
        VlcPlaybackState.playing => PlaybackStatus.playing,
        VlcPlaybackState.paused => PlaybackStatus.paused,
        VlcPlaybackState.ended => PlaybackStatus.ended,
        VlcPlaybackState.error => PlaybackStatus.error,
      },
      position: native.position,
      duration: native.duration,
      canSeek: native.isSeekable,
      videoSize: native.videoSize,
      isBuffering: native.isBuffering,
      speed: native.playbackSpeed,
      volume: native.volume,
      readSpeedMBps: _readSpeedMBps,
    );
  }

  @override
  Future<void> open(Uri uri) async {
    var input = uri;
    var options = mediaOptionsFor(uri);
    if (uri.path.toLowerCase().endsWith('.cda')) {
      if (!Platform.isWindows || !uri.isScheme('file')) {
        throw const MediaInputUnsupported(MediaInputProblem.audioDiscRequired);
      }
      final file = File.fromUri(uri);
      if (await file.length() != 44) {
        throw const FormatException('Invalid CDA reference size');
      }
      final track = CdaTrack.parse(await file.readAsBytes());
      options = track.optionsFor(
        uri,
        windows: true,
        driveType: opticalDriveType(uri),
      );
      input = Uri.parse('cdda://');
    }
    _session++;
    _readSpeedMeter.reset();
    _readSpeedMBps = null;
    _hasStarted = false;
    _ended = false;
    _lastActive = PlaybackStatus.playing;
    _subtitlePlaybackStatus = null;
    _source = uri;
    await _controller.setMedia(
      VlcMediaSource(uri: input, mediaOptions: options),
      autoPlay: true,
    );
    // The mode can be chosen before the native player exists.
    if (_controller.isAttached) {
      await _applyDeinterlace().catchError((Object _) {});
    }
  }

  /// Per-media libVLC options for [uri].
  @visibleForTesting
  static List<String> mediaOptionsFor(Uri uri, {TargetPlatform? platform}) {
    final path = uri.path.toLowerCase();
    // libVLC's own MPEG audio demuxer estimates time from the bitrate: after a
    // seek it ends playback early (seconds early on short files) and the
    // duration drifts. Its Ogg demuxer hands FLAC-in-Ogg to no decoder (no
    // sound). avformat plays both correctly, and Vorbis/Opus/FLAC in Ogg alike
    // (format tests `mp3`, `oga-flac`, `ogg-*`).
    if (['.mp3', '.oga', '.ogg'].any(path.endsWith)) {
      return [':demux=avformat'];
    }
    // VLCKit's native MP4 demuxer can stop reporting network playback time at
    // 250ms. avformat keeps progress and seek events working for these files.
    if ((platform ?? defaultTargetPlatform) == TargetPlatform.macOS &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        ['.mp4', '.m4v', '.mov'].any(path.endsWith)) {
      return [':demux=avformat'];
    }
    return [];
  }

  @override
  Future<void> play() async {
    if (_ended && _source != null) {
      await open(_source!);
      return;
    }
    await _controller.play();
  }

  @override
  Future<void> pause() async {
    if (_controller.isAttached) await _controller.pause();
  }

  @override
  Future<void> stop() async {
    _session++;
    _subtitlePlaybackStatus = null;
    if (_controller.isAttached) await _controller.stop();
    _source = null;
    _hasStarted = false;
    _ended = false;
    _readSpeedMeter.reset();
    _readSpeedMBps = null;
    value = const PlayerSnapshot();
  }

  @override
  Future<void> seek(Duration position) => _controller.seekTo(position);
  @override
  Future<void> setSpeed(double speed) => _controller.setPlaybackSpeed(speed);
  @override
  Future<void> setVolume(int volume) =>
      _controller.setVolume(volume.clamp(0, 100));

  /// Language of each selectable track, by position. libVLC's track
  /// descriptions carry no language on any platform, only a generated name
  /// ("Track 1 - [English]"); the media's track info has the container's
  /// language tag in the same order. Used only when the counts agree, so an
  /// added external subtitle or a missing parse never shifts languages onto
  /// the wrong track.
  Future<List<String?>?> _trackLanguages(
    List<VlcTrackDescription> tracks, {
    required bool audio,
  }) async {
    try {
      final info = await _controller.getMediaInfo();
      final languages = [
        for (final t in audio ? info.audioTracks : info.subtitleTracks)
          t.language,
      ];
      return languages.length == tracks.length ? languages : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<List<PlayerAudioTrack>> getAudioTracks() async {
    // libVLC lists a "Disable" entry with a negative id, which the plugin
    // refuses to select; muting is done through the volume instead.
    final tracks = [
      for (final track in await _controller.getAudioTracks())
        if (track.id >= 0) track,
    ];
    final languages = await _trackLanguages(tracks, audio: true);
    return [
      for (final (i, track) in tracks.indexed)
        PlayerAudioTrack(
          id: track.id,
          name: track.name,
          language: track.language ?? languages?[i],
        ),
    ];
  }

  @override
  Future<void> setAudioTrack(int id) => _controller.setAudioTrack(id);
  @override
  Future<List<PlayerSubtitleTrack>> getSubtitleTracks() async {
    // libVLC lists its own "disable" entry with a negative id; the app shows
    // a dedicated "off" row instead.
    final tracks = [
      for (final track in await _controller.getSubtitleTracks())
        if (track.id >= 0) track,
    ];
    final languages = await _trackLanguages(tracks, audio: false);
    return [
      for (final (i, track) in tracks.indexed)
        PlayerSubtitleTrack(
          id: track.id,
          name: track.name,
          language: track.language ?? languages?[i],
        ),
    ];
  }

  @override
  Future<void> setSubtitleTrack(int id) => _controller.setSubtitleTrack(id);
  @override
  Future<void> disableSubtitle() => _controller.disableSubtitle();
  @override
  bool get supportsExternalSubtitles => true;
  @override
  Future<void> addExternalSubtitle(Uri file) async {
    final before = value.status;
    // VLCKit (macOS and iOS) reports ESAdded, which vlc_player maps to idle.
    // Arm the override before the call: the event can arrive before the
    // method channel reply.
    final guard =
        [
          TargetPlatform.macOS,
          TargetPlatform.iOS,
        ].contains(defaultTargetPlatform) &&
        [PlaybackStatus.playing, PlaybackStatus.paused].contains(before);
    if (guard) _subtitlePlaybackStatus = before;
    try {
      await _controller.addSubtitle(file);
    } catch (_) {
      if (guard) _subtitlePlaybackStatus = null;
      rethrow;
    }
    if (guard) _onValue();
  }

  @override
  Future<PlayerDiscState?> getDiscState() async {
    if (!_controller.isAttached) return null;
    final state = await _controller.getDiscState();
    // Other media, such as Matroska editions, can have titles without a menu.
    if (state.titles.isEmpty) return null;
    final current = state.titles
        .where((title) => title.id == state.current)
        .firstOrNull;
    return PlayerDiscState(
      titles: [
        for (final title in state.titles)
          PlayerDiscTitle(
            id: title.id,
            name: title.name,
            duration: title.duration,
            isMenu: title.isMenu,
          ),
      ],
      current: current?.id,
      menuActive: current?.isMenu ?? false,
    );
  }

  @override
  Future<List<PlayerChapter>> getChapters() async {
    if (!_controller.isAttached) return const [];
    return vlcChapters(await _controller.getChapters());
  }

  @override
  Future<void> setDiscTitle(int id) => _controller.setTitle(id);

  @override
  Future<void> sendDiscAction(PlayerDiscAction action) => _controller.navigate(
    // libvlc_navigate_mode_t
    switch (action) {
      PlayerDiscAction.select => 0,
      PlayerDiscAction.up => 1,
      PlayerDiscAction.down => 2,
      PlayerDiscAction.left => 3,
      PlayerDiscAction.right => 4,
    },
  );

  @override
  bool get supportsDiscPointer =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  @override
  Future<void> sendDiscPointer(Offset position, {bool click = false}) =>
      _controller.sendMouse(
        position.dx.clamp(0.0, 1.0),
        position.dy.clamp(0.0, 1.0),
        click: click,
      );

  // libVLC's Android binding has no deinterlacing call.
  @override
  bool get supportsDeinterlace =>
      defaultTargetPlatform != TargetPlatform.android;

  PlayerDeinterlace? _deinterlace;

  @override
  Future<void> setDeinterlace(PlayerDeinterlace mode) async {
    if (!supportsDeinterlace) return;
    _deinterlace = mode;
    if (_controller.isAttached) await _applyDeinterlace();
  }

  Future<void> _applyDeinterlace() async {
    final mode = _deinterlace;
    if (mode == null) return;
    await _controller.setDeinterlace(switch (mode) {
      PlayerDeinterlace.auto => -1,
      PlayerDeinterlace.off => 0,
      PlayerDeinterlace.on => 1,
    });
  }

  @override
  bool get supportsDelays => true;
  @override
  bool get supportsSnapshot => true;
  @override
  bool get supportsMediaInfo => true;
  @override
  Future<void> setAudioDelay(Duration delay) =>
      _controller.setAudioDelay(delay);
  @override
  Future<void> setSubtitleDelay(Duration delay) =>
      _controller.setSubtitleDelay(delay);
  @override
  Future<Uint8List> takeSnapshot() {
    // VLCKit raises an Objective-C exception (and the app aborts) when no
    // video output exists, e.g. after the end of the media.
    if (!_controller.isAttached ||
        value.videoSize == null ||
        ![
          PlaybackStatus.playing,
          PlaybackStatus.paused,
        ].contains(value.status)) {
      return Future.error(StateError('No video frame to snapshot'));
    }
    return _controller.takeSnapshot();
  }

  @override
  Future<PlayerMediaInfo> getMediaInfo() async {
    final info = await _controller.getMediaInfo();
    return PlayerMediaInfo(
      title: info.title,
      tracks: [
        for (final track in [
          ...info.videoTracks,
          ...info.audioTracks,
          ...info.subtitleTracks,
        ])
          PlayerTrackInfo(
            type: track.type,
            codec: track.codec,
            language: track.language,
            bitrate: track.bitrate,
            width: track.width,
            height: track.height,
            channels: track.channels,
            sampleRate: track.sampleRate,
          ),
      ],
    );
  }

  @override
  Future<PlayerStats?> getStats() async {
    final stats = await _controller.getMediaStats();
    if (!stats.isAvailable) return null;
    final (hardware, decoder) = vlcDecoding(
      stats.videoDecoder,
      stats.hardwareDecoder,
    );
    // libVLC reports bitrates in bytes per microsecond × 1000 (as VLC's own
    // statistics panel does): × 8000 gives kbit/s.
    return PlayerStats(
      hardwareDecoding: hardware,
      hardwareDecoder: decoder,
      inputKbps: stats.inputBitrate * 8000,
      demuxKbps: stats.demuxBitrate * 8000,
      readBytes: stats.readBytes,
      decodedVideo: stats.decodedVideo,
      decodedAudio: stats.decodedAudio,
      displayedPictures: stats.displayedPictures,
      lostPictures: stats.lostPictures,
      playedAudioBuffers: stats.playedAudioBuffers,
      lostAudioBuffers: stats.lostAudioBuffers,
    );
  }

  @override
  Widget buildVideo() => VlcPlayer(controller: _controller);
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _session++;
    _statsTimer.cancel();
    _statsClock.stop();
    _controller.removeListener(_onValue);
    _controller.dispose();
    super.dispose();
  }
}

class PlayerVideoView extends StatelessWidget {
  const PlayerVideoView({super.key, required this.backend});
  final PlayerBackend backend;
  @override
  Widget build(BuildContext context) => backend.buildVideo();
}
