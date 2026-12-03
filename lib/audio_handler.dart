import 'package:audio_service/audio_service.dart' as svc;
import 'package:media_kit/media_kit.dart';

// Connects our player to Android's media notification, the lock screen,
// Bluetooth/headset buttons, and keeps playback alive in the background.
class PlayerAudioHandler extends svc.BaseAudioHandler {
  final Player player;
  final void Function() onStop;
  bool active = false; // true while something is loaded

  PlayerAudioHandler(this.player, this.onStop) {
    player.stream.playing.listen((_) => _broadcast());
    player.stream.buffering.listen((_) => _broadcast());
    player.stream.completed.listen((_) => _broadcast());
    player.stream.rate.listen((_) => _broadcast());
    player.stream.playlist.listen((_) => _broadcast());
    player.stream.duration.listen((d) {
      final cur = mediaItem.value;
      if (cur != null) mediaItem.add(cur.copyWith(duration: d));
    });
  }

  // Tell Android what is playing (title shown in the notification).
  void setNow(String id, String title, String album) {
    mediaItem.add(svc.MediaItem(
      id: id,
      title: title,
      album: album,
      duration: player.state.duration,
    ));
    _broadcast();
  }

  void deactivate() {
    active = false;
    mediaItem.add(null);
    _broadcast();
  }

  void _broadcast() {
    if (!active) {
      playbackState.add(svc.PlaybackState(
        processingState: svc.AudioProcessingState.idle,
        playing: false,
      ));
      return;
    }
    final playing = player.state.playing;
    playbackState.add(svc.PlaybackState(
      controls: [
        svc.MediaControl.skipToPrevious,
        svc.MediaControl.rewind,
        playing ? svc.MediaControl.pause : svc.MediaControl.play,
        svc.MediaControl.fastForward,
        svc.MediaControl.skipToNext,
      ],
      systemActions: const {
        svc.MediaAction.seek,
        svc.MediaAction.seekForward,
        svc.MediaAction.seekBackward,
      },
      androidCompactActionIndices: const [0, 2, 4],
      processingState: player.state.buffering
          ? svc.AudioProcessingState.buffering
          : svc.AudioProcessingState.ready,
      playing: playing,
      updatePosition: player.state.position,
      bufferedPosition: player.state.buffer,
      speed: player.state.rate,
    ));
  }

  Future<void> _by(int seconds) async {
    var t = player.state.position + Duration(seconds: seconds);
    if (t < Duration.zero) t = Duration.zero;
    final d = player.state.duration;
    if (d > Duration.zero && t > d) t = d;
    await player.seek(t);
    _broadcast();
  }

  @override
  Future<void> play() => player.play();

  @override
  Future<void> pause() => player.pause();

  @override
  Future<void> stop() async {
    onStop();
  }

  @override
  Future<void> seek(Duration position) async {
    await player.seek(position);
    _broadcast();
  }

  @override
  Future<void> skipToNext() => player.next();

  @override
  Future<void> skipToPrevious() => player.previous();

  @override
  Future<void> rewind() => _by(-10);

  @override
  Future<void> fastForward() => _by(10);
}
