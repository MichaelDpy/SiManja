import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/session_controller.dart';
import '../models/ai_chat_message.dart';
import '../models/ai_chat_privacy.dart';
import '../services/ai_chat_controller.dart';
import '../services/strip_markdown.dart';
import '../services/ai_chat_gateway.dart';
import '../widgets/session_scope.dart';
import 'ai_chat_privacy_dialog.dart';
import 'ai_chat_report_dialog.dart';

/// C13 screen, ready for A17 to place inside an authenticated navigation flow.
/// No route/MainShell change and no production AI transport are installed here.
class AiChatPage extends StatefulWidget {
  const AiChatPage({
    super.key,
    this.session,
    this.gateway = const UnavailableAiChatGateway(),
  });
  final SessionController? session;
  final AiChatGateway gateway;

  @override
  State<AiChatPage> createState() => _AiChatPageState();
}

class _AiChatPageState extends State<AiChatPage> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  final _scroll = ScrollController();
  final _bindingChanges = ValueNotifier<int>(0);
  AiChatController? _chat;
  bool _followOutput = true;
  int _messageCount = 0;
  String? _lastError;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      if (_scroll.hasClients) {
        _followOutput = _scroll.position.maxScrollExtent - _scroll.offset < 100;
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _bind(widget.session ?? SessionScope.maybeOf(context));
  }

  @override
  void didUpdateWidget(covariant AiChatPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(widget.session, oldWidget.session) ||
        !identical(widget.gateway, oldWidget.gateway)) {
      _bind(widget.session ?? SessionScope.maybeOf(context), replace: true);
    }
  }

  void _bind(SessionController? session, {bool replace = false}) {
    if (!replace && identical(_chat?.session, session)) return;
    _chat?.removeListener(_changed);
    _chat?.dispose();
    _chat = session == null
        ? null
        : AiChatController(session: session, gateway: widget.gateway);
    _chat?.addListener(_changed);
    _messageCount = 0;
    _lastError = null;
    _input.clear();
    _followOutput = true;
    // didUpdateWidget may run during build. Refresh open dialogs after the frame;
    // the old controller is already disposed and cannot send in the meantime.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _bindingChanges.value++;
    });
  }

  void _changed() {
    final chat = _chat;
    if (!mounted || chat == null) return;
    if (_input.text != chat.draft) {
      _input.value = TextEditingValue(
        text: chat.draft,
        selection: TextSelection.collapsed(offset: chat.draft.length),
      );
    }
    final changed =
        _messageCount != chat.messages.length || _lastError != chat.error;
    _messageCount = chat.messages.length;
    _lastError = chat.error;
    if (changed && _followOutput) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scroll.hasClients || !_followOutput) return;
        final reduceMotion =
            MediaQuery.maybeOf(context)?.disableAnimations ?? false;
        if (reduceMotion) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        } else {
          unawaited(
            _scroll.animateTo(
              _scroll.position.maxScrollExtent,
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOut,
            ),
          );
        }
      });
    }
  }

  void _send() {
    _followOutput = true;
    final chat = _chat;
    if (chat != null) unawaited(chat.send());
  }

  Future<void> _privacy() async {
    final chat = _chat;
    if (chat == null || !chat.authorized) return;
    final conversation = chat.conversationId;
    final disclosure = chat.disclosure;
    final choice = await showDialog<AiChatPrivacyChoice>(
      context: context,
      builder: (_) => _boundDialog(chat, AiChatPrivacyDialog(chat: chat)),
    );
    if (!mounted ||
        !identical(chat, _chat) ||
        conversation != chat.conversationId ||
        !chat.authorized) {
      return;
    }
    if (choice == AiChatPrivacyChoice.withdraw) {
      chat.withdrawConsent();
    } else if (choice == AiChatPrivacyChoice.accept && disclosure != null) {
      chat.grantConsent(disclosure);
    }
  }

  Widget _boundDialog(AiChatController owner, Widget child) => AnimatedBuilder(
    animation: _bindingChanges,
    builder: (context, _) => identical(owner, _chat)
        ? child
        : AlertDialog(
            title: const Text('Layanan asisten berubah'),
            content: const Text(
              'Tutup jendela ini dan tinjau kembali pengaturan layanan.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('Tutup'),
              ),
            ],
          ),
  );

  void _report(AiChatMessage message) {
    final chat = _chat;
    if (chat == null || !chat.authorized) return;
    unawaited(
      showDialog<void>(
        context: context,
        builder: (_) => _boundDialog(
          chat,
          AiChatReportDialog(chat: chat, responseId: message.id),
        ),
      ),
    );
  }

  Future<void> _newConversation() async {
    final chat = _chat;
    if (chat == null || !chat.authorized) return;
    final conversation = chat.conversationId;
    final confirm =
        chat.messages.isEmpty && chat.draft.isEmpty ||
        await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: const Text('Mulai percakapan baru?'),
                content: const Text(
                  'Percakapan dan draft di halaman ini akan dihapus. '
                  'Jawaban yang masih diproses tidak akan ditampilkan.',
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, false),
                    child: const Text('Batal'),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext, true),
                    child: const Text('Mulai baru'),
                  ),
                ],
              ),
            ) ==
            true;
    if (confirm &&
        mounted &&
        identical(chat, _chat) &&
        conversation == chat.conversationId) {
      _followOutput = true;
      chat.newConversation();
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _chat?.removeListener(_changed);
    _chat?.dispose();
    _input.dispose();
    _focus.dispose();
    _scroll.dispose();
    _bindingChanges.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final chat = _chat;
    return chat == null
        ? _screen(null)
        : AnimatedBuilder(
            animation: chat,
            builder: (context, _) => _screen(chat),
          );
  }

  Widget _screen(AiChatController? chat) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.smart_toy_outlined),
            SizedBox(width: 10),
            Flexible(
              child: Text('Asisten SIMANJA', overflow: TextOverflow.ellipsis),
            ),
          ],
        ),
        actions: [
          IconButton(
            tooltip: 'Privasi asisten',
            onPressed: chat?.authorized == true ? _privacy : null,
            icon: const Icon(Icons.privacy_tip_outlined),
          ),
          IconButton(
            tooltip: 'Percakapan baru',
            onPressed: chat?.authorized == true ? _newConversation : null,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: chat == null || !chat.authorized
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          chat?.accessMessage ?? 'Masuk terlebih dahulu untuk menggunakan asisten.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  )
                : LayoutBuilder(
                    builder: (context, bounds) => Column(
                      children: [
                        Expanded(
                          child: ListView(
                            key: const Key('ai-chat-history'),
                            controller: _scroll,
                            keyboardDismissBehavior:
                                ScrollViewKeyboardDismissBehavior.onDrag,
                            padding: const EdgeInsets.all(16),
                            children: [
                              if (!chat.configured)
                                _notice(
                                  title: 'Asisten AI belum terhubung',
                                  body: 'Layanan AI belum dikonfigurasi. kamu dapat menyiapkan draft; pesan belum akan dikirim.',
                                  icon: Icons.info_outline,
                                ),
                              if (chat.configured && !chat.hasConsent)
                                _notice(
                                  title: 'Persetujuan diperlukan',
                                  body: 'Tinjau layanan dan penggunaan data sebelum mengirim pesan.',
                                  icon: Icons.privacy_tip_outlined,
                                  action: TextButton(
                                    style: TextButton.styleFrom(
                                      foregroundColor: colors.onSurface,
                                    ),
                                    onPressed: _privacy,
                                    child: const Text('Tinjau privasi AI'),
                                  ),
                                ),
                              if (chat.messages.isEmpty) _empty(chat),
                              for (final message in chat.messages)
                                _bubble(message),
                              if (chat.pending) ...[
                                Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Semantics(
                                    liveRegion: true,
                                    child: const Row(
                                      children: [
                                        SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        ),
                                        SizedBox(width: 12),
                                        Flexible(
                                          child: Text('Menunggu jawaban…'),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: chat.cancelReply,
                                  child: const Text('Berhenti menunggu'),
                                ),
                              ],
                              if (chat.error != null)
                                Semantics(
                                  liveRegion: true,
                                  child: _notice(
                                    title: 'Pesan belum terkirim',
                                    body: chat.error!,
                                    icon: Icons.error_outline,
                                    error: true,
                                    action: TextButton.icon(
                                      onPressed: chat.canRetry
                                          ? () {
                                              _followOutput = true;
                                              unawaited(chat.retry());
                                            }
                                          : null,
                                      icon: const Icon(Icons.refresh),
                                      label: const Text('Coba lagi'),
                                    ),
                                  ),
                                ),
                              if (chat.conversationFull)
                                _notice(
                                  title: 'Percakapan sudah penuh',
                                  body: 'Mulai percakapan baru untuk melanjutkan.',
                                  icon: Icons.chat_bubble_outline,
                                ),
                            ],
                          ),
                        ),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: (bounds.maxHeight * .6).clamp(
                              0.0,
                              300.0,
                            ),
                          ),
                          child: SingleChildScrollView(
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.end,
                                    children: [
                                      Expanded(
                                        child: TextField(
                                          key: const Key('ai-chat-input'),
                                          controller: _input,
                                          focusNode: _focus,
                                          minLines: 1,
                                          maxLines: bounds.maxHeight < 400
                                              ? 2
                                              : 4,
                                          readOnly: chat.pending,
                                          autocorrect: false,
                                          enableSuggestions: false,
                                          maxLength:
                                              AiChatController.maxPromptLength,
                                          maxLengthEnforcement:
                                              MaxLengthEnforcement.none,
                                          textInputAction:
                                              TextInputAction.newline,
                                          onChanged: chat.setDraft,
                                          onSubmitted: (_) => _send(),
                                          decoration: InputDecoration(
                                            labelText: 'Pesan',
                                            hintText: 'Tulis pertanyaanmu',
                                            alignLabelWithHint: true,
                                            counterText:
                                                '${chat.draft.length}/${AiChatController.maxPromptLength}',
                                            counterStyle: TextStyle(
                                              color: colors.onSurfaceVariant,
                                            ),
                                            errorText:
                                                chat.draft.length >
                                                    AiChatController
                                                        .maxPromptLength
                                                ? AiChatController.promptTooLongMessage
                                                : null,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Padding(
                                        padding: const EdgeInsets.only(
                                          bottom: 22,
                                        ),
                                        child: Material(
                                          color: chat.canSend
                                              ? colors.primary
                                              : colors.surfaceContainerHighest,
                                          shape: const CircleBorder(),
                                          child: IconButton(
                                            key: const Key('ai-chat-send'),
                                            tooltip: 'Kirim pesan',
                                            onPressed: chat.canSend
                                                ? _send
                                                : null,
                                            icon: const Icon(Icons.send),
                                            color: colors.onPrimary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Riwayat hanya disimpan sementara di halaman ini.',
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }

  Widget _notice({
    required String title,
    required String body,
    required IconData icon,
    bool error = false,
    Widget? action,
  }) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: error ? colors.errorContainer : colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                icon,
                color: error
                    ? colors.onErrorContainer
                    : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  title,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    color: error ? colors.onErrorContainer : colors.onSurface,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            body,
            style: TextStyle(
              color: error ? colors.onErrorContainer : colors.onSurface,
            ),
          ),
          ?action,
        ],
      ),
    );
  }

  Widget _empty(AiChatController chat) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.smart_toy_outlined, size: 36),
        const SizedBox(height: 12),
        Text(
          'Apa yang ingin kamu tanyakan?',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(
          'Mulai dari pertanyaan tentang penggunaan SIMANJA.',
          style: TextStyle(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 16),
        for (final example in const [
          'Bagaimana cara mencatat pengeluaran?',
          'Apa bedanya pemasukan dan pengeluaran?',
          'Bagaimana membaca laporan bulanan?',
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: OutlinedButton(
              onPressed: () {
                chat.setDraft(example);
                _focus.requestFocus();
              },
              child: Text(example),
            ),
          ),
      ],
    ),
  );

  Widget _bubble(AiChatMessage message) {
    final user = message.role == AiChatRole.user;
    final colors = Theme.of(context).colorScheme;
    final color = user ? colors.onPrimaryContainer : colors.onSurface;
    return Align(
      alignment: user ? Alignment.centerRight : Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: .9,
        child: Container(
          key: ValueKey(message.id),
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: user ? colors.primaryContainer : colors.surface,
            border: Border.all(color: colors.outlineVariant),
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user ? 'Anda' : 'Asisten',
                style: Theme.of(context).textTheme.labelLarge
                    ?.copyWith(color: color),
              ),
              const SizedBox(height: 8),
              SelectableText(user ? message.text : stripMarkdown(message.text), style: TextStyle(color: color)),
              if (!user && (_chat?.reportsAvailable ?? false)) ...[
                const SizedBox(height: 8),
                TextButton.icon(
                  style: TextButton.styleFrom(foregroundColor: color),
                  onPressed: () => _report(message),
                  icon: const Icon(Icons.flag_outlined),
                  label: Text(
                    _chat?.reportStatus(message.id) == AiChatReportStatus.sent
                        ? 'Laporan diterima'
                        : 'Laporkan jawaban',
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
