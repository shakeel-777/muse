import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'dart:io';
import 'main.dart'; // To access playGlobal
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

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
    if (!mounted) return;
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

  Future<void> _deletePlaylist(String name) async {
    final prefs = await SharedPreferences.getInstance();
    final keys = prefs.getStringList('playlists_keys') ?? [];
    keys.remove(name);
    await prefs.setStringList('playlists_keys', keys);
    await prefs.remove('playlist_$name');
    _loadPlaylists();
  }

  void _renamePlaylist(String oldName) {
    String newName = oldName;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF282828),
        title: const Text('Rename Playlist', style: TextStyle(color: Colors.white)),
        content: TextFormField(
          autofocus: true,
          initialValue: oldName,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFF1DB954))),
            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: Color(0xFF1DB954))),
          ),
          onChanged: (v) => newName = v,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel', style: TextStyle(color: Colors.grey))),
          TextButton(
            onPressed: () async {
              if (newName.isNotEmpty && newName != oldName) {
                final prefs = await SharedPreferences.getInstance();
                final keys = prefs.getStringList('playlists_keys') ?? [];
                final oldIdx = keys.indexOf(oldName);
                if (oldIdx != -1 && !keys.contains(newName)) {
                  keys[oldIdx] = newName;
                  await prefs.setStringList('playlists_keys', keys);
                  final items = prefs.getStringList('playlist_$oldName') ?? [];
                  await prefs.setStringList('playlist_$newName', items);
                  await prefs.remove('playlist_$oldName');
                  _loadPlaylists();
                }
              }
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('Save', style: TextStyle(color: Color(0xFF1DB954))),
          ),
        ],
      ),
    );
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
      body: ListView.builder(
              itemCount: _playlists.length + 1, // +1 for Liked Songs
              itemBuilder: (context, index) {
                if (index == 0) {
                  return ListTile(
                    leading: Container(
                      width: 50, height: 50,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(colors: [Color(0xFF4A0E0E), Color(0xFF8B0000)]),
                        borderRadius: BorderRadius.circular(8)
                      ),
                      child: const Icon(Icons.favorite, color: Colors.white),
                    ),
                    title: const Text('Liked Songs', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    subtitle: ValueListenableBuilder<Set<String>>(
                      valueListenable: likedSongs,
                      builder: (_, liked, _) => Text('${liked.length} songs', style: const TextStyle(color: Colors.grey)),
                    ),
                    onTap: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const LikedSongsScreen()));
                    },
                  );
                }
                final p = _playlists[index - 1];
                return ListTile(
                  leading: Container(
                    width: 50, height: 50,
                    decoration: BoxDecoration(color: const Color(0xFF282828), borderRadius: BorderRadius.circular(8)),
                    child: const Icon(Icons.queue_music, color: Color(0xFF1DB954)),
                  ),
                  title: Text(p, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  trailing: PopupMenuButton<String>(
                    icon: const Icon(Icons.more_vert, color: Colors.grey),
                    color: const Color(0xFF282828),
                    onSelected: (val) {
                      if (val == 'rename') _renamePlaylist(p);
                      if (val == 'delete') _deletePlaylist(p);
                    },
                    itemBuilder: (ctx) => [
                      const PopupMenuItem(value: 'rename', child: Text('Rename', style: TextStyle(color: Colors.white))),
                      const PopupMenuItem(value: 'delete', child: Text('Delete', style: TextStyle(color: Colors.red))),
                    ],
                  ),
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
    final saved = prefs.getStringList('playlist_${widget.playlistName}') ?? [];
    final existing = saved.where((path) => File(path).existsSync()).toList();
    await prefs.setStringList('playlist_${widget.playlistName}', existing);
    if (!mounted) return;
    setState(() {
      _songs = existing;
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
                    final name = songDisplayName(path);
                    final imgPath = coverArtPathFor(path);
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


class LikedSongsScreen extends StatefulWidget {
  const LikedSongsScreen({super.key});
  @override
  State<LikedSongsScreen> createState() => _LikedSongsScreenState();
}

class _LikedSongsScreenState extends State<LikedSongsScreen> {
  bool _loading = false;

  void _playAll() {
    final liked = likedSongs.value.toList();
    if (liked.isEmpty) return;
    
    // Convert paths to playable format
    gStreamQueue = [];
    gPlaylist = [];
    gPlaylistIndex = 0;
    
    // We can't synchronously build the stream queue from titles without searching YouTube.
    // So if they are all streams, we just play the first one.
    _playItem(liked[0]);
  }

  Future<void> _playItem(String item) async {
    if (item.startsWith('TITLE:') || item.contains('/cache/')) {
      if (mounted) setState(() => _loading = true);
      final query = item.startsWith('TITLE:')
          ? item.substring(6)
          : item.split('/').last.replaceAll(RegExp(r'\.(m4a|mp3|webm|ogg|aac)$'), '');

      final yt = YoutubeExplode(httpClient: YoutubeHttpClient(CustomHttpClient()));
      try {
        final results = await yt.search.search('$query audio');
        if (results.isNotEmpty) {
          gStreamQueue = List<dynamic>.from(results);
          gStreamQueueIndex = 0;
          playStreamGlobal(results.first);
        }
      } catch (_) {} finally {
        yt.close();
      }
      if (mounted) setState(() => _loading = false);
    } else {
      // Local file
      gStreamQueue = [];
      gStreamQueueIndex = -1;
      gPlaylist = likedSongs.value
          .where((s) => !s.startsWith('TITLE:') && !s.contains('/cache/') && File(s).existsSync())
          .toList();
      gPlaylistIndex = gPlaylist.indexOf(item);
      if (gPlaylistIndex == -1) gPlaylistIndex = 0;
      playGlobal(item);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF121212),
      appBar: AppBar(
        title: const Text('Liked Songs', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        backgroundColor: const Color(0xFF121212),
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(Icons.play_circle_fill, color: Color(0xFF1DB954), size: 32),
            onPressed: _playAll,
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: ValueListenableBuilder<Set<String>>(
        valueListenable: likedSongs,
        builder: (context, liked, _) {
          final items = liked.toList();
          if (items.isEmpty) {
            return const Center(child: Text("No liked songs yet.", style: TextStyle(color: Colors.grey)));
          }
          return Stack(
            children: [
              ListView.builder(
                itemCount: items.length,
                itemBuilder: (context, index) {
                  final item = items[index];
                  final isOldTemp = item.contains('/cache/');
                  final isStream = item.startsWith('TITLE:') || isOldTemp;
                  final title = item.startsWith('TITLE:') ? item.substring(6) : item.split('/').last.replaceAll(RegExp(r'\.(m4a|mp3|webm|ogg|aac)$'), '');
                  
                  return ListTile(
                    leading: Container(
                      width: 50, height: 50,
                      decoration: BoxDecoration(color: const Color(0xFF282828), borderRadius: BorderRadius.circular(8)),
                      child: Icon(isStream ? Icons.cloud : Icons.music_note, color: const Color(0xFF1DB954)),
                    ),
                    title: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    subtitle: Text(isStream ? 'Streaming' : 'Downloaded', style: const TextStyle(color: Colors.grey, fontSize: 12)),
                    trailing: IconButton(
                      icon: const Icon(Icons.favorite, color: Colors.red),
                      onPressed: () => toggleLike(item),
                    ),
                    onTap: () => _playItem(item),
                  );
                },
              ),
              if (_loading)
                Container(
                  color: Colors.black54,
                  child: const Center(child: CircularProgressIndicator(color: Color(0xFF1DB954))),
                )
            ],
          );
        },
      ),
    );
  }
}
