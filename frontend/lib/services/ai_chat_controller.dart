import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/session_controller.dart';
import '../models/ai_chat_message.dart';
import 'ai_chat_gateway.dart';

/// Page-owned, ephemeral conversation. Invalidating a generation ignores a
/// late result; it does not claim to cancel transport/provider computation.
class AiChatController extends ChangeNotifier {
  AiChatController({
    required this.session,
    this.gateway = const UnavailableAiChatGateway(),
  }) {
    _synchronize(notify: false);
    session.addListener(_sessionChanged);
  }

  static const maxPromptLength = 2000;
  static const maxReplyLength = 8000;
  static const maxTurns = 20;
  static const maxHistoryMessages = 12;
  static const maxHistoryLength = 12000;
  static const requestTimeout = Duration(seconds: 30);

  final SessionController session;
  final AiChatGateway gateway;
  final _messages = <AiChatMessage>[];
  String? _uid;
  int _revision = -1;
  int _epoch = 0;
  int _attempt = 0;
  bool _authorized = false;
  bool _disposed = false;
  bool _pending = false;
  String _draft = '';
  String _conversationId = _newId();
  String? _error;
  AiChatRequest? _failed;
  Completer<String>? _waiting;
  Timer? _timeout;

  List<AiChatMessage> get messages => List.unmodifiable(_messages);
  String get draft => _draft;
  String get conversationId => _conversationId;
  String? get error => _error;
  bool get pending => _pending;
  bool get authorized => !_disposed && _authorized && _accessAllowed();
  bool get available => gateway.isAvailable;
  bool get conversationFull =>
      _messages.where((m) => m.role == AiChatRole.assistant).length >= maxTurns;
  bool get canSend =>
      authorized &&
      available &&
      !_pending &&
      !conversationFull &&
      _draft.trim().isNotEmpty &&
      _draft.length <= maxPromptLength;
  bool get canRetry =>
      canSend && _failed != null && _draft.trim() == _failed!.prompt;

  String get accessMessage => session.state.dataAccessSuspended
      ? 'Asisten tidak tersedia selama penghapusan akun diproses.'
      : session.checking
      ? 'Memeriksa sesi akun…'
      : 'Masuk terlebih dahulu untuk menggunakan asisten.';

  static String _newId() {
    final random = Random.secure();
    return 'chat_${List.generate(16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';
  }

  bool _accessAllowed() {
    final uid = session.user?.uid;
    return uid != null &&
        session.auth.currentUser?.uid == uid &&
        session.state.sessionUid == uid &&
        !session.checking &&
        !session.signingOut &&
        session.error == null &&
        !session.state.dataAccessSuspended;
  }

  void _sessionChanged() => _synchronize();
  void _synchronize({bool notify = true}) {
    if (_disposed) return;
    final uid = session.user?.uid;
    final revision = session.state.sessionRevision;
    final allowed = _accessAllowed();
    final ownerChanged = uid != _uid || revision != _revision;
    if (!ownerChanged && allowed == _authorized) return;
    _uid = uid;
    _revision = revision;
    _authorized = allowed;
    if (ownerChanged || !allowed) _clear();
    if (notify) notifyListeners();
  }

  void _clear() {
    _epoch++;
    _timeout?.cancel();
    _timeout = null;
    final waiting = _waiting;
    _waiting = null;
    if (waiting != null && !waiting.isCompleted) {
      waiting.completeError(const AiChatException(AiChatFailure.cancelled));
    }
    if (!_disposed) _conversationId = _newId();
    _messages.clear();
    _draft = '';
    _error = null;
    _pending = false;
    _failed = null;
  }

  void setDraft(String value) {
    if (_disposed || _pending || !authorized || _draft == value) return;
    _draft = value;
    notifyListeners();
  }

  void newConversation() {
    if (_disposed) return;
    _synchronize(notify: false);
    _clear();
    notifyListeners();
  }

  List<AiChatMessage> _history() {
    final completed = _messages
        .where((m) => _failed == null || m.id != _failed!.requestId)
        .toList();
    final result = <AiChatMessage>[];
    var length = 0;
    for (var index = completed.length - 2; index >= 0; index -= 2) {
      final pair = completed.sublist(index, index + 2);
      final size = pair.fold<int>(0, (sum, m) => sum + m.text.length);
      if (result.length + 2 > maxHistoryMessages ||
          length + size > maxHistoryLength) {
        break;
      }
      result.insertAll(0, pair);
      length += size;
    }
    return result;
  }

  bool _current(int epoch, int attempt, String? uid, int revision) =>
      !_disposed &&
      _epoch == epoch &&
      _attempt == attempt &&
      _uid == uid &&
      _revision == revision &&
      session.state.sessionRevision == revision &&
      session.user?.uid == uid &&
      _accessAllowed();

  Future<String> _reply(AiChatRequest request) {
    final waiting = Completer<String>();
    final timeout = Timer(requestTimeout, () {
      if (!waiting.isCompleted) waiting.completeError(TimeoutException('chat'));
    });
    _waiting = waiting;
    _timeout = timeout;
    unawaited(
      Future<String>.sync(() => gateway.reply(request)).then<void>(
        (answer) {
          if (!waiting.isCompleted) waiting.complete(answer);
        },
        onError: (Object error, StackTrace stack) {
          if (!waiting.isCompleted) waiting.completeError(error, stack);
        },
      ),
    );
    return waiting.future.whenComplete(() {
      timeout.cancel();
      if (identical(_waiting, waiting)) {
        _waiting = null;
        _timeout = null;
      }
    });
  }

  Future<void> retry() async {
    if (canRetry) await send();
  }

  Future<void> send() async {
    if (_disposed) return;
    _synchronize();
    if (_pending || !authorized) return;
    final prompt = _draft.trim();
    if (!available ||
        prompt.isEmpty ||
        _draft.length > maxPromptLength ||
        conversationFull) {
      _error = !available
          ? aiChatErrorMessage(AiChatFailure.unavailable)
          : prompt.isEmpty
          ? 'Tulis pesan terlebih dahulu.'
          : _draft.length > maxPromptLength
          ? 'Pesan maksimal 2.000 karakter.'
          : 'Percakapan sudah penuh. Mulai percakapan baru untuk melanjutkan.';
      notifyListeners();
      return;
    }
    final history = _history();
    final request = _failed?.prompt == prompt
        ? _failed!
        : AiChatRequest(
            requestId: _newId(),
            conversationId: _conversationId,
            prompt: prompt,
            history: history,
          );
    if (_failed != null) {
      _messages.removeWhere((m) => m.id == _failed!.requestId);
    }
    _failed = null;
    _messages.add(
      AiChatMessage(id: request.requestId, role: AiChatRole.user, text: prompt),
    );
    _pending = true;
    _error = null;
    final epoch = _epoch,
        attempt = ++_attempt,
        uid = _uid,
        revision = _revision;
    notifyListeners();
    if (!_current(epoch, attempt, uid, revision)) return;
    try {
      final answer = await _reply(request);
      if (!_current(epoch, attempt, uid, revision)) return;
      if (answer.length > maxReplyLength) {
        throw const AiChatException(AiChatFailure.outputTooLong);
      }
      if (answer.trim().isEmpty) {
        throw const AiChatException(AiChatFailure.invalidResponse);
      }
      _messages.add(
        AiChatMessage(
          id: '${request.requestId}:answer',
          role: AiChatRole.assistant,
          text: answer.trim(),
        ),
      );
      _draft = '';
    } catch (failure) {
      if (!_current(epoch, attempt, uid, revision)) return;
      _failed = request;
      _error = aiChatErrorMessage(
        failure is TimeoutException
            ? AiChatFailure.timeout
            : failure is AiChatException
            ? failure.kind
            : AiChatFailure.unknown,
      );
    } finally {
      if (_current(epoch, attempt, uid, revision)) {
        _pending = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    session.removeListener(_sessionChanged);
    _disposed = true;
    _clear();
    super.dispose();
  }
}
