import 'package:flutter/material.dart';

import '../services/room_controller.dart';

class LobbyScreen extends StatefulWidget {
  final RoomController controller;
  const LobbyScreen({super.key, required this.controller});

  @override
  State<LobbyScreen> createState() => _LobbyScreenState();
}

class _LobbyScreenState extends State<LobbyScreen> {
  late final TextEditingController _nameController;
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _createPinController = TextEditingController();
  bool _isBusy = false;
  bool _pinDialogOpen = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(
      text: widget.controller.displayName,
    );
    final inviteRoom = Uri.base.queryParameters['room'];
    if (inviteRoom != null && inviteRoom.trim().isNotEmpty) {
      _codeController.text = inviteRoom.trim().toUpperCase();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _codeController.dispose();
    _createPinController.dispose();
    super.dispose();
  }

  Future<void> _onCreateRoom() async {
    setState(() => _isBusy = true);
    await widget.controller.createRoom(
      _nameController.text,
      pin: _createPinController.text,
    );
    if (mounted) setState(() => _isBusy = false);
  }

  Future<void> _onJoinRoom() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) return;
    setState(() => _isBusy = true);
    await widget.controller.joinRoom(code, _nameController.text);
    if (mounted) setState(() => _isBusy = false);
  }

  void _maybeShowPinDialog() {
    if (!widget.controller.pinPromptNeeded || _pinDialogOpen) return;
    _pinDialogOpen = true;
    final pinInput = TextEditingController();

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) {
        _pinDialogOpen = false;
        return;
      }
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AnimatedBuilder(
          animation: widget.controller,
          builder: (context, _) {
            if (!widget.controller.pinPromptNeeded) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (Navigator.of(ctx).canPop()) Navigator.of(ctx).pop();
              });
            }
            return AlertDialog(
              backgroundColor: const Color(0xFF0D0D0D),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(18),
                side: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
              ),
              title: const Row(
                children: [
                  Icon(Icons.lock_rounded, size: 20, color: Colors.white),
                  SizedBox(width: 8),
                  Text(
                    'Room PIN Required',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'Enter the room PIN to join.',
                    style: TextStyle(fontSize: 13, color: Color(0xFFA3A3A3)),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinInput,
                    autofocus: true,
                    obscureText: true,
                    keyboardType: TextInputType.number,
                    maxLength: 12,
                    decoration: const InputDecoration(
                      hintText: 'Enter PIN',
                      counterText: '',
                    ),
                    onSubmitted: (val) => widget.controller.submitPin(val),
                  ),
                  if (widget.controller.pinError != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      widget.controller.pinError!,
                      style: const TextStyle(
                        color: Color(0xFFFCA5A5),
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () {
                    widget.controller.cancelPinPrompt();
                    Navigator.of(ctx).pop();
                  },
                  child: const Text('Cancel'),
                ),
                ElevatedButton(
                  onPressed: () => widget.controller.submitPin(pinInput.text),
                  child: const Text('Join'),
                ),
              ],
            );
          },
        ),
      );
      pinInput.dispose();
      _pinDialogOpen = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    _maybeShowPinDialog();
    final error = widget.controller.errorMessage;
    final updateService = widget.controller.updateService;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AnimatedBuilder(
                    animation: updateService,
                    builder: (context, _) {
                      final info = updateService.availableUpdate;
                      if (info == null) return const SizedBox.shrink();
                      final busy = updateService.isInstalling;
                      final status = updateService.status;
                      final progress = updateService.downloadProgress;
                      return Container(
                        margin: const EdgeInsets.only(bottom: 14),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 12,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFF121212),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: Colors.white.withValues(alpha: 0.2),
                          ),
                        ),
                        child: Row(
                          children: [
                            const Icon(
                              Icons.system_update_rounded,
                              color: Colors.white,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    busy
                                        ? 'Updating to ${info.versionTag}'
                                        : 'Update available (${info.versionTag})',
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                      fontSize: 13.5,
                                    ),
                                  ),
                                  Text(
                                    status ??
                                        (info.localFilePath != null
                                            ? 'Downloaded and ready to install'
                                            : 'New release ready on GitHub'),
                                    style: const TextStyle(
                                      fontSize: 11.5,
                                      color: Color(0xFFA3A3A3),
                                    ),
                                  ),
                                  if (progress != null) ...[
                                    const SizedBox(height: 6),
                                    ClipRRect(
                                      borderRadius: BorderRadius.circular(3),
                                      child: LinearProgressIndicator(
                                        value: progress,
                                        minHeight: 3,
                                        backgroundColor: Colors.white12,
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            ElevatedButton(
                              onPressed: busy
                                  ? null
                                  : updateService.installOrOpenUpdate,
                              style: ElevatedButton.styleFrom(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                ),
                                minimumSize: const Size(0, 34),
                              ),
                              child: busy
                                  ? const SizedBox(
                                      width: 14,
                                      height: 14,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                      ),
                                    )
                                  : const Text(
                                      'Update',
                                      style: TextStyle(fontSize: 12),
                                    ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  Container(
                    padding: const EdgeInsets.all(24),
                    decoration: BoxDecoration(
                      color: const Color(0xFF0D0D0D),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: Colors.white.withValues(alpha: 0.1),
                      ),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Row(
                          children: [
                            Container(
                              width: 48,
                              height: 48,
                              decoration: BoxDecoration(
                                borderRadius: BorderRadius.circular(14),
                                color: Colors.white,
                              ),
                              child: Padding(
                                padding: const EdgeInsets.all(5),
                                child: Image.asset(
                                  'assets/branding/logo.png',
                                  fit: BoxFit.contain,
                                  semanticLabel: 'StreamSync',
                                ),
                              ),
                            ),
                            const SizedBox(width: 14),
                            const Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'StreamSync',
                                    style: TextStyle(
                                      fontSize: 22,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  SizedBox(height: 2),
                                  Text(
                                    'Play together on every phone',
                                    style: TextStyle(
                                      fontSize: 13,
                                      color: Color(0xFF94A0B8),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 22),
                        const Text(
                          'Your Name',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF94A0B8),
                          ),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _nameController,
                          maxLength: 24,
                          decoration: const InputDecoration(
                            hintText: 'e.g. Alex',
                            counterText: '',
                          ),
                        ),
                        const SizedBox(height: 16),
                        Row(
                          children: [
                            Expanded(
                              child: TextField(
                                controller: _codeController,
                                textCapitalization:
                                    TextCapitalization.characters,
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  letterSpacing: 2.0,
                                  fontWeight: FontWeight.w600,
                                ),
                                decoration: const InputDecoration(
                                  hintText: 'ROOM CODE',
                                ),
                                onSubmitted: (_) => _onJoinRoom(),
                              ),
                            ),
                            const SizedBox(width: 10),
                            FilledButton.tonal(
                              onPressed: _isBusy ? null : _onJoinRoom,
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(84, 48),
                              ),
                              child: const Text('Join'),
                            ),
                          ],
                        ),
                        const Padding(
                          padding: EdgeInsets.only(top: 6),
                          child: Text(
                            'Enter the room code from your host.',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 11,
                              color: Color(0xFF737373),
                            ),
                          ),
                        ),
                        const SizedBox(height: 18),
                        Row(
                          children: [
                            Expanded(
                              child: Divider(
                                color: Colors.white.withValues(alpha: 0.1),
                              ),
                            ),
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 12),
                              child: Text(
                                'or create a room',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Color(0xFF94A0B8),
                                ),
                              ),
                            ),
                            Expanded(
                              child: Divider(
                                color: Colors.white.withValues(alpha: 0.1),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 14),
                        TextField(
                          controller: _createPinController,
                          maxLength: 12,
                          obscureText: true,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            hintText: 'Set Room PIN (optional)',
                            counterText: '',
                            prefixIcon: Icon(
                              Icons.lock_outline_rounded,
                              size: 19,
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        ElevatedButton(
                          onPressed: _isBusy ? null : _onCreateRoom,
                          style: ElevatedButton.styleFrom(
                            minimumSize: const Size.fromHeight(48),
                          ),
                          child: _isBusy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.black,
                                  ),
                                )
                              : const Text('Create Room'),
                        ),
                        if (error != null) ...[
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(10),
                            decoration: BoxDecoration(
                              color: const Color(0xFFEF4444)
                                  .withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: const Color(0xFFEF4444)
                                    .withValues(alpha: 0.3),
                              ),
                            ),
                            child: Text(
                              error,
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Color(0xFFFCA5A5),
                                fontSize: 13,
                              ),
                            ),
                          ),
                        ],
                      ],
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
}
