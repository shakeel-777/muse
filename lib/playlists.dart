import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'main.dart'; // To access playGlobal

class PlaylistsScreen extends StatefulWidget {
  const PlaylistsScreen({super.key});
  @override
  State<PlaylistsScreen> createState() => _PlaylistsScreenState();
}

class _PlaylistsScreenState extends State<PlaylistsScreen> {
  List<String> _playlists = [];

  @override
  void initState() {
    super.initState();
    _loadPlaylists();
  }

  Future<void> _loadPlaylists() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _playlists = prefs.getStringList('playlists_keys') ?? [];
    });
  }

  Future<void> _createPlaylist(String name) async {
    if (name.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getStringList('playlists_keys') ?? [];
    if (!keys.contains(name)) {
      keys.add(name);
      await prefs.setStringList('playlists_keys', keys);
      await prefs.setStringList('playlist_$name', []); // empty list of paths
      _loadPlaylists();
    }
  }

  void _showCreateDialog() {
    String name = "";
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF282828),
        title: const Text('New Playlist', style: TextStyle(color: Colors.white)),
        content: TextField(
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'e.g. Workout',
            hintStyle: TextStyle(color: Colors.grey),
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFF1DB954))),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFF1DB954))),
          ),
          onChanged: (v) => name = v,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel', style: TextStyle(color: Colors.grey)),
          ),
          TextButton(
            onPressed: () {
              _createPlaylist(name);
              Navigator.pop(ctx);
            },
            child: const Text('Create', style: TextStyle(color: Color(0xFF1DB954))),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        title: const Text('Playlists', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF121212),
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.add, color: Colors.white),
            onPressed: _showCreateDialog,
          )
        ],
      ),
      body: _playlists.isEmpty
          ? const Center(child: Text("No playlists yet. Tap + to create one!", style: TextStyle(color: Colors.grey)))
          : ListView.builder(
              itemCount: _playlists.length,
              itemBuilder: (context, index) {
                final p = _playlists[index];
                return ListTile(
                  leading: Container(
                    width: 50, height: 50,
                    decoration: BoxDecoration(color: const Color(0xFF282828), borderRadius: BorderRadius.circular(8)),
                    child: const Icon(Icons.queue_music, color: Color(0xFF1DB954)),
                  ),
                  title: Text(p, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  trailing: const Icon(Icons.chevron_right, color: Colors.grey),
                  onTap: () {
                    Navigator.push(context, MaterialPageRoute(builder: (_) => PlaylistDetailScreen(playlistName: p)));
                  },
                );
              },
            ),
    );
  }
}

class PlaylistDetailScreen extends StatefulWidget {
  final String playlistName;
  const PlaylistDetailScreen({super.key, required this.playlistName});

  @override
  State<PlaylistDetailScreen> createState() => _PlaylistDetailScreenState();
}

class _PlaylistDetailScreenState extends State<PlaylistDetailScreen> {
  List<String> _songs = [];

  @override
  void initState() {
    super.initState();
    _loadSongs();
  }

  Future<void> _loadSongs() async {
    final prefs = await SharedPreferences.getInstance();
    setState(() {
      _songs = prefs.getStringList('playlist_${widget.playlistName}') ?? [];
      _songs = _songs.where((path) => File(path).existsSync()).toList();
      prefs.setStringList('playlist_${widget.playlistName}', _songs);
    });
  }
  
  Future<void> _removeSong(int index) async {
    final prefs = await SharedPreferences.getInstance();
    _songs.removeAt(index);
    await prefs.setStringList('playlist_${widget.playlistName}', _songs);
    setState(() {});
  }

  void _playAll() {
    if (_songs.isEmpty) return;
    gPlaylist = List.from(_songs);
    gPlaylistIndex = 0;
    playGlobal(gPlaylist[0]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        backgroundColor: const Color(0xFF121212),
        title: Text(widget.playlistName, style: const TextStyle(color: Colors.white)),
        iconTheme: const IconThemeData(color: Colors.white),
      ),
      floatingActionButton: _songs.isNotEmpty ? FloatingActionButton(
        backgroundColor: const Color(0xFF1DB954),
        onPressed: _playAll,
        child: const Icon(Icons.play_arrow, color: Colors.black, size: 32),
      ) : null,
      bottomNavigationBar: const MiniPlayer(),
      body: _songs.isEmpty
          ? const Center(child: Text("Empty playlist. Add songs from your Library!", style: TextStyle(color: Colors.grey)))
          : ValueListenableBuilder<String?>(
              valueListenable: nowPlayingPath,
              builder: (context, playingPath, _) {
                return ListView.builder(
                  itemCount: _songs.length,
                  itemBuilder: (context, index) {
                    final path = _songs[index];
                    final name = path.split('/').last.replaceAll('.m4a', '');
                    final imgPath = path.replaceAll('.m4a', '.jpg');
                    final hasImg = File(imgPath).existsSync();
                    final isCurrent = playingPath == path;
                    
                    return Dismissible(
                      key: Key(path + index.toString()),
                      direction: DismissDirection.endToStart,
                      onDismissed: (_) => _removeSong(index),
                      background: Container(
                        color: Colors.red,
                        alignment: Alignment.centerRight,
                        padding: const EdgeInsets.only(right: 20),
                        child: const Icon(Icons.delete, color: Colors.white),
                      ),
                      child: ListTile(
                        leading: Container(
                          width: 50, height: 50,
                          decoration: BoxDecoration(
                            color: const Color(0xFF282828),
                            borderRadius: BorderRadius.circular(8),
                            image: hasImg ? DecorationImage(image: FileImage(File(imgPath)), fit: BoxFit.cover) : null,
                          ),
                          child: hasImg ? null : Icon(Icons.music_note, color: isCurrent ? const Color(0xFF1DB954) : Colors.grey),
                        ),
                        title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, 
                          style: TextStyle(color: isCurrent ? const Color(0xFF1DB954) : Colors.white, fontWeight: isCurrent ? FontWeight.bold : FontWeight.normal)),
                        trailing: isCurrent 
                            ? const Icon(Icons.equalizer, color: Color(0xFF1DB954))
                            : const Icon(Icons.play_arrow, color: Colors.grey),
                        onTap: () {
                          gPlaylist = List.from(_songs);
                          gPlaylistIndex = index;
                          playGlobal(path);
                        },
                      ),
                    );
                  },
                );
              }
            ),
    );
  }
}
