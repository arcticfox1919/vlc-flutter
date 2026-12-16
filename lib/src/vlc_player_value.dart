part of 'player.dart';

@immutable
class VlcPlayerValue {
  const VlcPlayerValue.uninitialized() : this(state: VlcPlayerState.idle);
  const VlcPlayerValue({required this.state, this.error});
  final VlcPlayerState state;
  final String? error;

  VlcPlayerValue copyWith({VlcPlayerState? state, String? error}) =>
      VlcPlayerValue(state: state ?? this.state, error: error);

  @override
  bool operator ==(Object other) =>
      other is VlcPlayerValue && state == other.state && error == other.error;
  @override
  int get hashCode => Object.hash(state, error);
}
