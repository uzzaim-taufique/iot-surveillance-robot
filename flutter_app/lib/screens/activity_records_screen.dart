import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../models/analytics_models.dart';
import '../services/api_service.dart';

/// Paginated, filterable table of activity episodes from PostgreSQL.
class ActivityRecordsScreen extends StatefulWidget {
  const ActivityRecordsScreen({
    super.key,
    required this.api,
    this.initialFilter = const RecordsFilter(),
  });

  final ApiService api;
  final RecordsFilter initialFilter;

  @override
  State<ActivityRecordsScreen> createState() => _ActivityRecordsScreenState();
}

class _ActivityRecordsScreenState extends State<ActivityRecordsScreen> {
  static const _pageSize = 25;
  static const _activityColors = {
    'standing': Color(0xFF36D6B0),
    'walking': Colors.orangeAccent,
    'running': Colors.redAccent,
  };

  late RecordsFilter _filter;
  late final TextEditingController _track;
  Timer? _debounce;
  String _sort = 'newest';
  int _offset = 0;
  bool _loading = false;
  String? _error;
  ActivityPage? _page;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter;
    _track = TextEditingController(text: _filter.track);
    unawaited(_load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _track.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final request = ++_request;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final page = await widget.api.activities(
        filter: _filter,
        limit: _pageSize,
        offset: _offset,
        sort: _sort,
      );
      if (!mounted || request != _request) return;
      setState(() {
        _page = page;
        _loading = false;
      });
    } on ApiException catch (error) {
      if (!mounted || request != _request) return;
      setState(() {
        _error = error.message;
        _loading = false;
      });
    }
  }

  void _apply(RecordsFilter filter) {
    _filter = filter;
    _offset = 0;
    unawaited(_load());
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: _filter.date ?? now,
      firstDate: DateTime(now.year - 3),
      lastDate: now,
    );
    if (picked != null) _apply(_filter.copyWith(date: () => picked));
  }

  String _time(DateTime? time) {
    if (time == null) return '—';
    String two(int v) => v.toString().padLeft(2, '0');
    return '${apiDate(time)} ${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
  }

  Widget _dropdown<T>({
    required String label,
    required T? value,
    required Map<T?, String> options,
    required ValueChanged<T?> onChanged,
  }) {
    return SizedBox(
      width: 170,
      child: DropdownButtonFormField<T?>(
        initialValue: value,
        decoration: InputDecoration(labelText: label, border: const OutlineInputBorder()),
        items: [
          for (final entry in options.entries)
            DropdownMenuItem<T?>(value: entry.key, child: Text(entry.value)),
        ],
        onChanged: onChanged,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final page = _page;
    final total = page?.total ?? 0;
    final last = math.min(_offset + _pageSize, total);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text('Activity records', style: Theme.of(context).textTheme.headlineSmall),
              ),
              IconButton(
                tooltip: 'Refresh',
                onPressed: _loading ? null : () => unawaited(_load()),
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          const Text(
            'Continuous standing, walking and running episodes saved by the database '
            'logger. Track IDs are temporary camera tracks, not identities.',
            style: TextStyle(color: Colors.white60),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _dropdown<String>(
                label: 'Activity',
                value: _filter.activityType,
                options: const {null: 'All', 'standing': 'Standing', 'walking': 'Walking', 'running': 'Running'},
                onChanged: (value) => _apply(_filter.copyWith(activityType: () => value)),
              ),
              _dropdown<String>(
                label: 'Camera',
                value: _filter.cameraSource,
                options: const {null: 'Both', 'external': 'External', 'robot': 'Robot'},
                onChanged: (value) => _apply(_filter.copyWith(cameraSource: () => value)),
              ),
              _dropdown<String>(
                label: 'Sort',
                value: _sort,
                options: const {'newest': 'Newest first', 'oldest': 'Oldest first', 'longest': 'Longest first'},
                onChanged: (value) {
                  _sort = value ?? 'newest';
                  _apply(_filter);
                },
              ),
              SizedBox(
                width: 220,
                child: TextField(
                  controller: _track,
                  decoration: const InputDecoration(
                    labelText: 'Track ID contains',
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (value) {
                    _debounce?.cancel();
                    _debounce = Timer(
                      const Duration(milliseconds: 400),
                      () => _apply(_filter.copyWith(track: value)),
                    );
                  },
                ),
              ),
              OutlinedButton.icon(
                onPressed: _pickDate,
                icon: const Icon(Icons.event),
                label: Text(_filter.date == null ? 'Any date' : apiDate(_filter.date!)),
              ),
              if (_filter.date != null)
                TextButton(
                  onPressed: () => _apply(_filter.copyWith(date: () => null)),
                  child: const Text('Clear date'),
                ),
            ],
          ),
          const SizedBox(height: 16),
          if (_loading) const LinearProgressIndicator(minHeight: 2) else const SizedBox(height: 2),
          const SizedBox(height: 8),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!, textAlign: TextAlign.center))
                : page == null
                ? const SizedBox()
                : page.items.isEmpty
                ? const Center(child: Text('No records match these filters.'))
                : SingleChildScrollView(
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: DataTable(
                        headingRowColor: WidgetStateProperty.all(const Color(0xFF152033)),
                        columns: const [
                          DataColumn(label: Text('Started')),
                          DataColumn(label: Text('Activity')),
                          DataColumn(label: Text('Duration (s)'), numeric: true),
                          DataColumn(label: Text('Camera')),
                          DataColumn(label: Text('Track')),
                          DataColumn(label: Text('Windows'), numeric: true),
                          DataColumn(label: Text('Mean speed'), numeric: true),
                          DataColumn(label: Text('Run mode')),
                        ],
                        rows: [
                          for (final record in page.items)
                            DataRow(
                              cells: [
                                DataCell(Text(_time(record.startedAt))),
                                DataCell(
                                  Text(
                                    record.activityType.toUpperCase() + (record.isOpen ? ' (ongoing)' : ''),
                                    style: TextStyle(
                                      color: _activityColors[record.activityType],
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                DataCell(Text(record.durationSec.toStringAsFixed(1))),
                                DataCell(Text(record.cameraSource)),
                                DataCell(
                                  Tooltip(
                                    message: record.trackId ?? 'No track',
                                    child: Text(record.shortTrack),
                                  ),
                                ),
                                DataCell(Text('${record.windowCount}')),
                                DataCell(
                                  Text(record.meanSpeed?.toStringAsFixed(2) ?? '—'),
                                ),
                                DataCell(Text(record.sessionMode)),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Text(total == 0 ? 'No records' : '${_offset + 1}–$last of $total'),
              const Spacer(),
              IconButton(
                tooltip: 'Previous page',
                onPressed: _loading || _offset == 0
                    ? null
                    : () {
                        _offset = math.max(0, _offset - _pageSize);
                        unawaited(_load());
                      },
                icon: const Icon(Icons.chevron_left),
              ),
              IconButton(
                tooltip: 'Next page',
                onPressed: _loading || _offset + _pageSize >= total
                    ? null
                    : () {
                        _offset += _pageSize;
                        unawaited(_load());
                      },
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
          const Text(
            'Speed is in torso lengths per second (the monitor’s normalised hip speed).',
            style: TextStyle(color: Colors.white54, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
