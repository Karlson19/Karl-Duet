/// A failure whose message is fit to show the user as-is.
class ConnectFlowException implements Exception {
  final String message;
  const ConnectFlowException(this.message);
  @override
  String toString() => message;
}
