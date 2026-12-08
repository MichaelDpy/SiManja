import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../core/session_controller.dart';
import '../models/ai_chat_message.dart';
import '../models/ai_chat_privacy.dart';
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

  // Harus sama dengan CloudAiChatGateway.maxPrompt (dijaga test).
  static const maxPromptLength = 1000;
  static const promptTooLongMessage = 'Pesan maksimal 1.000 karakter.';
  static const maxRetries = 2;
  // Tiap kirim ulang memakai 1 jatah harian di server (tanpa dedup).
  static Duration retryCooldown = const Duration(seconds: 5);
  static const _quotaFallback = Duration(minutes: 30);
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
  Completer<AiChatReply>? _waiting;
  Timer? _timeout;
  Timer? _cooldownTimer;
  DateTime? _retryAt;
  DateTime? _quotaUntil;
  int _retries = 0;
  AiChatDisclosure? _consent;
  final _reportStatus = <String, AiChatReportStatus>{};
  final _reportErrors = <String, String>{};
  final _reportRequests = <String, AiChatReport>{};
  final _reportWaiting = <String, Completer<AiChatReportReceipt>>{};
  final _reportTimers = <String, Timer>{};

  List<AiChatMessage> get messages => List.unmodifiable(_messages);
  String get draft => _draft;
  String get conversationId => _conversationId;
  String? get error => _error;
  bool get pending => _pending;
  bool get authorized => !_disposed && _authorized && _accessAllowed();
  bool get available => gateway.isAvailable;
  AiChatDisclosure? get disclosure => gateway.disclosure;
  bool get configured => available && disclosure?.isComplete == true;
  bool get hasConsent => authorized && _consent?.matches(disclosure) == true;
  bool get reportsAvailable => configured && gateway.reportsAvailable;
  AiChatReportStatus reportStatus(String id) =>
      _reportStatus[id] ?? AiChatReportStatus.idle;
  String? reportError(String id) => _reportErrors[id];
  bool get conversationFull =>
      _messages.where((m) => m.role == AiChatRole.assistant).length >= maxTurns;
  bool get canSend =>
      authorized &&
      configured &&
      hasConsent &&
      !_pending &&
      !conversationFull &&
      _draft.trim().isNotEmpty &&
      _draft.length <= maxPromptLength;
  bool get quotaExhausted =>
      _quotaUntil != null && DateTime.now().isBefore(_quotaUntil!);
  bool get canRetry =>
      canSend &&
      !quotaExhausted &&
      _failed != null &&
      _draft.trim() == _failed!.prompt &&
      _retries < maxRetries &&
      (_retryAt == null || !DateTime.now().isBefore(_retryAt!));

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
    final policyChanged =
        _consent != null && (!_consent!.matches(disclosure) || !configured);
    if (!ownerChanged && allowed == _authorized && !policyChanged) return;
    _uid = uid;
    _revision = revision;
    _authorized = allowed;
    if (ownerChanged || !allowed || policyChanged) _clear(resetConsent: true);
    if (notify) notifyListeners();
  }

  void _clear({bool resetConsent = false}) {
    _epoch++;
    if (resetConsent) _consent = null;
    _timeout?.cancel();
    _timeout = null;
    _cooldownTimer?.cancel();
    _cooldownTimer = null;
    _retryAt = null;
    _retries = 0;
    if (resetConsent) _quotaUntil = null;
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
    for (final timer in _reportTimers.values) {
      timer.cancel();
    }
    for (final report in _reportWaiting.values) {
      if (!report.isCompleted) {
        report.completeError(const AiChatException(AiChatFailure.cancelled));
      }
    }
    _reportTimers.clear();
    _reportWaiting.clear();
    _reportRequests.clear();
    _reportStatus.clear();
    _reportErrors.clear();
  }

  bool grantConsent(AiChatDisclosure reviewed) {
    if (_disposed) return false;
    _synchronize();
    if (!authorized || !configured || !reviewed.matches(disclosure)) {
      return false;
    }
    _consent = reviewed;
    _error = null;
    notifyListeners();
    return true;
  }

  void withdrawConsent() {
    if (_disposed) return;
    _clear(resetConsent: true);
    notifyListeners();
  }

  /// Stops local waiting only. A future adapter must handle transport separately.
  void cancelReply() {
    final waiting = _waiting;
    if (!_disposed && waiting != null && !waiting.isCompleted) {
      waiting.completeError(const AiChatException(AiChatFailure.cancelled));
    }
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

  bool _ownerCurrent(int epoch, String? uid, int revision) =>
      !_disposed &&
      _epoch == epoch &&
      _uid == uid &&
      _revision == revision &&
      session.state.sessionRevision == revision &&
      session.user?.uid == uid &&
      _accessAllowed() &&
      hasConsent;

  bool _current(int epoch, int attempt, String? uid, int revision) =>
      _attempt == attempt && _ownerCurrent(epoch, uid, revision);

  Future<AiChatReply> _reply(AiChatRequest request) {
    final waiting = Completer<AiChatReply>();
    final timeout = Timer(requestTimeout, () {
      if (!waiting.isCompleted) waiting.completeError(TimeoutException('chat'));
    });
    _waiting = waiting;
    _timeout = timeout;
    unawaited(
      Future<AiChatReply>.sync(() => gateway.reply(request)).then<void>(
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
    if (!configured ||
        !hasConsent ||
        prompt.isEmpty ||
        _draft.length > maxPromptLength ||
        conversationFull) {
      _error = !configured
          ? aiChatErrorMessage(AiChatFailure.unavailable)
          : !hasConsent
          ? aiChatErrorMessage(AiChatFailure.consentRequired)
          : prompt.isEmpty
          ? 'Tulis pesan terlebih dahulu.'
          : _draft.length > maxPromptLength
          ? promptTooLongMessage
          : 'Percakapan sudah penuh. Mulai percakapan baru untuk melanjutkan.';
      notifyListeners();
      return;
    }
    final isRetry = _failed?.prompt == prompt;
    // Cegah panggilan server yang pasti sia-sia / memboroskan jatah.
    if (quotaExhausted ||
        (isRetry &&
            (_retries >= maxRetries ||
                (_retryAt != null && DateTime.now().isBefore(_retryAt!))))) {
      _error = quotaExhausted
          ? aiChatErrorMessage(AiChatFailure.rateLimited, resetAt: _quotaUntil)
          : _retries >= maxRetries
          ? 'Sudah dicoba ulang $maxRetries kali. Ubah pesanmu atau coba beberapa saat lagi; tiap percobaan memakai jatah harian.'
          : 'Tunggu beberapa detik sebelum mencoba lagi.';
      notifyListeners();
      return;
    }
    if (isRetry) _retries++;
    final history = _history();
    final request = isRetry
        ? _failed!
        : AiChatRequest(
            requestId: _newId(),
            conversationId: _conversationId,
            prompt: prompt,
            disclosureVersion: _consent!.version,
            history: history,
          );
    if (!isRetry) _retries = 0;
    if (_failed != null) {
      _messages.removeWhere((m) => m.id == _failed!.requestId);
    }
    _failed = null;
    _messages.add(
      AiChatMessage(id: request.requestId, role: AiChatRole.user, text: prompt),
    );
    _pending = true;
    _error = null;
    // Kosongkan kotak ketik segera; dipulihkan di catch bila gagal.
    final typed = _draft;
    _draft = '';
    final epoch = _epoch,
        attempt = ++_attempt,
        uid = _uid,
        revision = _revision;
    notifyListeners();
    if (!_current(epoch, attempt, uid, revision)) return;
    try {
      final answer = await _reply(request);
      _synchronize();
      if (!_current(epoch, attempt, uid, revision)) return;
      if (answer.text.length > maxReplyLength) {
        throw const AiChatException(AiChatFailure.outputTooLong);
      }
      if (answer.text.trim().isEmpty ||
          answer.requestId != request.requestId ||
          answer.conversationId != request.conversationId ||
          !RegExp(r'^[A-Za-z0-9_-]{1,128}$').hasMatch(answer.responseId) ||
          _messages.any((m) => m.id == answer.responseId)) {
        throw const AiChatException(AiChatFailure.invalidResponse);
      }
      _messages.add(
        AiChatMessage(
          id: answer.responseId,
          requestId: request.requestId,
          role: AiChatRole.assistant,
          text: answer.text.trim(),
        ),
      );
    } catch (failure) {
      _synchronize();
      if (!_current(epoch, attempt, uid, revision)) return;
      _failed = request;
      _draft = typed; // gagal: tulisan pengguna dikembalikan
      final kind = failure is TimeoutException
          ? AiChatFailure.timeout
          : failure is AiChatException
          ? failure.kind
          : AiChatFailure.unknown;
      
      final resetAt = failure is AiChatException ? failure.resetAt : null;
      if (kind == AiChatFailure.rateLimited) {
        _quotaUntil = resetAt ?? DateTime.now().add(_quotaFallback);
      } else {
        _retryAt = DateTime.now().add(retryCooldown);
        _cooldownTimer?.cancel();
        _cooldownTimer = Timer(retryCooldown, () {
          if (!_disposed) notifyListeners();
        });
      }
      _error = aiChatErrorMessage(kind, resetAt: resetAt);
      if (_retryable(kind) && _retries < maxRetries) {
        _error = '$_error Mencoba lagi memakai 1 dari 20 jatah pesan harian.';
      }
    } finally {
      if (_current(epoch, attempt, uid, revision)) {
        _pending = false;
        notifyListeners();
      }
    }
  }

  bool _retryable(AiChatFailure k) =>
      k != AiChatFailure.rateLimited &&
      k != AiChatFailure.invalidRequest &&
      k != AiChatFailure.unauthenticated &&
      k != AiChatFailure.forbidden;

  bool canReport(String responseId) =>
      authorized &&
      hasConsent &&
      reportsAvailable &&
      reportStatus(responseId) != AiChatReportStatus.pending &&
      reportStatus(responseId) != AiChatReportStatus.sent &&
      _messages.any(
        (m) =>
            m.id == responseId &&
            m.role == AiChatRole.assistant &&
            m.requestId != null,
      );

  Future<void> report(
    String responseId, {
    required AiChatReportReason? reason,
    bool includeAnswer = false,
  }) async {
    if (_disposed) return;
    _synchronize();
    if (!canReport(responseId)) return;
    if (reason == null) {
      _reportStatus[responseId] = AiChatReportStatus.failed;
      _reportErrors[responseId] = 'Pilih kategori laporan terlebih dahulu.';
      notifyListeners();
      return;
    }
    final message = _messages.firstWhere((m) => m.id == responseId);
    final answer = includeAnswer ? message.text : null;
    final previous = _reportRequests[responseId];
    final request = previous?.reason == reason && previous?.answer == answer
        ? previous!
        : AiChatReport(
            reportId: _newId(),
            conversationId: _conversationId,
            requestId: message.requestId!,
            responseId: responseId,
            disclosureVersion: _consent!.version,
            reason: reason,
            answer: answer,
          );
    _reportRequests[responseId] = request;
    _reportStatus[responseId] = AiChatReportStatus.pending;
    _reportErrors.remove(responseId);
    final epoch = _epoch, uid = _uid, revision = _revision;
    bool current() =>
        _ownerCurrent(epoch, uid, revision) &&
        identical(_reportRequests[responseId], request);
    notifyListeners();
    if (!current()) return;
    final waiting = Completer<AiChatReportReceipt>();
    final timer = Timer(requestTimeout, () {
      if (!waiting.isCompleted) {
        waiting.completeError(TimeoutException('report'));
      }
    });
    _reportWaiting[responseId] = waiting;
    _reportTimers[responseId] = timer;
    unawaited(
      Future<AiChatReportReceipt>.sync(() => gateway.report(request))
          .then<void>(
            (receipt) {
              if (!waiting.isCompleted) waiting.complete(receipt);
            },
            onError: (Object error, StackTrace stack) {
              if (!waiting.isCompleted) waiting.completeError(error, stack);
            },
          ),
    );
    try {
      final receipt = await waiting.future;
      _synchronize();
      if (!current()) return;
      if (receipt.reportId != request.reportId) {
        throw const AiChatException(AiChatFailure.invalidResponse);
      }
      _reportStatus[responseId] = AiChatReportStatus.sent;
    } catch (_) {
      _synchronize();
      if (!current()) return;
      _reportStatus[responseId] = AiChatReportStatus.failed;
      _reportErrors[responseId] =
          'Penerimaan laporan belum terkonfirmasi. kamu dapat mencoba lagi.';
    } finally {
      timer.cancel();
      if (current()) {
        _reportWaiting.remove(responseId);
        _reportTimers.remove(responseId);
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    session.removeListener(_sessionChanged);
    _disposed = true;
    _clear(resetConsent: true);
    super.dispose();
  }
}
