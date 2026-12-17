import 'package:flutter/material.dart';
import 'package:llamadart/llamadart.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

void main() => runApp(const MaterialApp(home: ChatScreen()));

class ChatDb {
  static Future<Database>? _db;

  static Future<Database> get db => _db ??= _open();

  static Future<Database> _open() async {
    return openDatabase(
      p.join(await getDatabasesPath(), 'chat.db'),
      version: 1,
      onCreate: (db, _) => db.execute(
        'CREATE TABLE messages('
        'id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'role TEXT NOT NULL, '
        'text TEXT NOT NULL, '
        'created_at INTEGER NOT NULL)',
      ),
    );
  }

  static Future<void> add(String role, String text) async {
    await (await db).insert('messages', {
      'role': role,
      'text': text,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  static Future<List<Map<String, Object?>>> all() async =>
      (await db).query('messages', orderBy: 'id DESC');

  static Future<void> clear() async => (await db).delete('messages');
}

/// Pehli baar model download hota hai, uske baad cache se offline chalta hai.
const modelSource =
    'hf://unsloth/Qwen3.5-2B-GGUF/Qwen3.5-2B-Q4_K_M.gguf';

/// [history] purane se naye order mein honi chahiye.
Future<String> getBotReply(
    LlamaEngine engine,
    List<Map<String, Object?>> history,
    void Function(String) onText) async {
  final stream = engine.create(
    [
      const LlamaChatMessage.fromText(
        role: LlamaChatRole.system,
        text: 'You are a helpful assistant. Reply briefly, in the same '
            'language and script as the user. If the user writes Hinglish '
            '(Roman Hindi), reply in Hinglish.',
      ),
      for (final m in history)
        LlamaChatMessage.fromText(
          role: m['role'] == 'user'
              ? LlamaChatRole.user
              : LlamaChatRole.assistant,
          text: m['text'] as String,
        ),
    ],
    params: const GenerationParams(maxTokens: 512),
  );

  final raw = StringBuffer();
  var clean = '';
  await for (final chunk in stream) {
    raw.write(chunk.choices.first.delta.content ?? '');
    clean = raw
        .toString()
        .replaceAll(RegExp(r'<think>[\s\S]*?(</think>|$)'), '')
        .trim();
    onText(clean);
  }
  return clean;
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  List<Map<String, Object?>> _messages = [];
  bool _busy = false;
  LlamaEngine? _engine;
  String? _loadError;
  String _partial = ''; // ban raha jawab

  @override
  void initState() {
    super.initState();
    _load();
    _loadModel();
  }

  Future<void> _loadModel() async {
    setState(() => _loadError = null);
    try {
      final engine = await LlamaEngine.load(
        LlamaModel(ModelSource.parse(modelSource)),
      );
      if (!mounted) {
        await engine.dispose();
        return;
      }
      setState(() => _engine = engine);
    } catch (e) {
      if (mounted) setState(() => _loadError = '$e');
    }
  }

  @override
  void dispose() {
    _engine?.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final rows = await ChatDb.all();
    if (mounted) setState(() => _messages = rows);
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    final engine = _engine;
    if (text.isEmpty || _busy || engine == null) return;
    _input.clear();
    setState(() => _busy = true);
    try {
      await ChatDb.add('user', text);
      await _load();
      // Sirf aakhri 7 messages bhejo, taaki reply tez rahe.
      final history = _messages.take(7).toList().reversed.toList();
      final reply = await getBotReply(engine, history, (t) {
        if (mounted) setState(() => _partial = t);
      });
      await ChatDb.add(
          'bot', reply.isEmpty ? 'Jawab nahi ban paya, dobara pucho.' : reply);
      _partial = '';
      await _load();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Error: $e')));
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _partial = '';
        });
      }
    }
  }

  Future<void> _clear() async {
    await ChatDb.clear();
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Offline Chat'),
        actions: [
          IconButton(
            icon: const Icon(Icons.delete),
            onPressed: _busy ? null : _clear,
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: ListView.builder(
                reverse: true,
                itemCount: _messages.length,
                itemBuilder: (context, i) {
                  final m = _messages[i];
                  final mine = m['role'] == 'user';
                  return Align(
                    alignment:
                        mine ? Alignment.centerRight : Alignment.centerLeft,
                    child: Container(
                      margin: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 4),
                      padding: const EdgeInsets.all(12),
                      constraints: const BoxConstraints(maxWidth: 300),
                      decoration: BoxDecoration(
                        color: mine
                            ? Colors.blue.shade100
                            : Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(m['text'] as String),
                    ),
                  );
                },
              ),
            ),
            if (_busy && _partial.isNotEmpty)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 200),
                child: SingleChildScrollView(
                  reverse: true,
                  padding: const EdgeInsets.all(12),
                  child: Text(_partial),
                ),
              ),
            if (_engine == null && _loadError == null)
              const Padding(
                padding: EdgeInsets.all(8),
                child: Text('Model load ho raha hai. Pehli baar download '
                    'mein time lagega, app band mat karo.'),
              ),
            if (_loadError != null)
              TextButton(
                onPressed: _loadModel,
                child: Text('Model load nahi hua. Dobara try karo\n$_loadError',
                    maxLines: 5),
              ),
            if (_busy || (_engine == null && _loadError == null))
              const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      decoration: const InputDecoration(
                        hintText: 'Message likho...',
                        border: OutlineInputBorder(),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.send),
                    onPressed: _busy || _engine == null ? null : _send,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
