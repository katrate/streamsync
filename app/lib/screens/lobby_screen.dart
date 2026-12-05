import 'package:flutter/foundation.dart';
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
  final TextEditingController _pinController = TextEditingController();
  bool _isBusy = false;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.controller.displayName);
    final inviteRoom = Uri.base.queryParameters['room'];
    if (inviteRoom != null && inviteRoom.trim().isNotEmpty) {
      _codeController.text = inviteRoom.trim().toUpperCase();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _codeController.dispose();
    _pinController.dispose();
    super.dispose();
  }

  Future<void> _onCreateRoom({bool useCloud = true}) async {
    setState(() => _isBusy = true);
    await widget.controller.createRoom(
      _nameController.text,
      useCloud: useCloud,
      pin: _pinController.text,
    );
    if (mounted) setState(() => _isBusy = false);
  }

  Future<void> _onJoinRoom() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) return;
    setState(() => _isBusy = true);
    await widget.controller.joinRoom(
      code,
      _nameController.text,
      pin: _pinController.text,
    );
    if (mounted) setState(() => _isBusy = false);
  }

  @override
  Widget build(BuildContext context) {
    final error = widget.controller.errorMessage;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: Container(
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: const Color(0xFF131722),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white.withValues(alpha: 0.08)),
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
                            gradient: const LinearGradient(
                              colors: [Color(0xFF6366F1), Color(0xFF8B5CF6)],
                            ),
                          ),
                          child: const Icon(Icons.music_note_rounded, color: Colors.white, size: 26),
                        ),
                        const SizedBox(width: 14),
                        const Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                'StreamSync',
                                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
                              ),
                              SizedBox(height: 2),
                              Text(
                                'Play together on every phone',
                                style: TextStyle(fontSize: 13, color: Color(0xFF94A0B8)),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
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
                    const SizedBox(height: 12),
                    TextField(
                      controller: _pinController,
                      maxLength: 12,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        hintText: 'Room PIN (optional)',
                        counterText: '',
                        prefixIcon: Icon(Icons.lock_outline_rounded, size: 19),
                      ),
                    ),
                    const SizedBox(height: 18),
                    ElevatedButton(
                      onPressed: _isBusy ? null : () => _onCreateRoom(useCloud: true),
                      style: ElevatedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                      ),
                      child: _isBusy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                            )
                          : const Text('Create Room'),
                    ),
                    if (!kIsWeb) ...[
                      const SizedBox(height: 10),
                      OutlinedButton(
                        onPressed: _isBusy ? null : () => _onCreateRoom(useCloud: false),
                        style: OutlinedButton.styleFrom(
                          minimumSize: const Size.fromHeight(44),
                          side: BorderSide(color: Colors.white.withValues(alpha: 0.14)),
                        ),
                        child: const Text('Create Local Wi-Fi Room (No Server)'),
                      ),
                    ],
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.1))),
                        const Padding(
                          padding: EdgeInsets.symmetric(horizontal: 12),
                          child: Text(
                            'or join with a code',
                            style: TextStyle(fontSize: 12, color: Color(0xFF94A0B8)),
                          ),
                        ),
                        Expanded(child: Divider(color: Colors.white.withValues(alpha: 0.1))),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _codeController,
                            textCapitalization: TextCapitalization.characters,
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
                    if (error != null) ...[
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: const Color(0xFFEF4444).withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: const Color(0xFFEF4444).withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          error,
                          textAlign: TextAlign.center,
                          style: const TextStyle(color: Color(0xFFFCA5A5), fontSize: 13),
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    const Text(
                      'Connect devices on the same Wi-Fi or mobile hotspot. No external server needed.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: Color(0xFF94A0B8)),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
