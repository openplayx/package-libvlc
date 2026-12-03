enum MediaInputProblem { audioDiscRequired, protectedAudio }

/// Expected input limitations, distinct from a decoder crash. Frontends can
/// show a localized explanation and avoid retrying with another decoder.
class MediaInputUnsupported implements Exception {
  const MediaInputUnsupported(this.problem);
  final MediaInputProblem problem;
  @override
  String toString() => 'MediaInputUnsupported(${problem.name})';
}
