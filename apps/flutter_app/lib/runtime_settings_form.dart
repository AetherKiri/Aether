import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';

/// Presents controls authored by native runtimes and returns their typed values.
Widget? runtimeSettingsForm(
  String argument, {
  Stream<Uint8List?>? slotPreview,
  ValueChanged<int?>? onSlotPreview,
}) {
  final Object? form;
  try {
    form = jsonDecode(argument);
  } on FormatException {
    return null;
  }
  if (form is! Map || form['title'] is! String || form['items'] is! List) {
    return null;
  }
  final raw = form['items'] as List;
  if (raw.isEmpty || raw.length > 256) return null;
  final items = <_FormItem>[];
  final ids = <String>{};
  for (final item in raw) {
    if (item is! Map ||
        (item['text'] != null && item['text'] is! String) ||
        (item['page'] != null &&
            (item['page'] is! int || (item['page'] as int) < 0))) {
      return null;
    }
    final kind = item['kind'];
    final id = item['id'];
    final value = item['value'];
    final defaultValue = item['default'];
    if (kind != 'label' && (id is! String || id.isEmpty || !ids.add(id))) {
      return null;
    }
    Object? initial;
    _SlotList? slots;
    switch (kind) {
      case 'label':
      case 'preview':
        break;
      case 'button':
        if (item['text'] is! String) return null;
      case 'select':
      case 'tabs':
        final selected = item['selected'];
        final options = item['options'];
        if (options is! List ||
            options.isEmpty ||
            options.length > 4096 ||
            options.any((option) => option is! String) ||
            selected is! int ||
            selected < 0 ||
            selected >= options.length ||
            (defaultValue != null &&
                (defaultValue is! int ||
                    defaultValue < 0 ||
                    defaultValue >= options.length))) {
          return null;
        }
        initial = selected;
      case 'multiline':
        if (value is! String ||
            (defaultValue != null && defaultValue is! String)) {
          return null;
        }
        initial = value;
      case 'check':
      case 'radio':
        if (value is! bool ||
            (defaultValue != null && defaultValue is! bool) ||
            (kind == 'radio' && item['group'] is! String)) {
          return null;
        }
        initial = value;
      case 'slider':
        final max = item['max'];
        if (max is! int ||
            max <= 0 ||
            value is! int ||
            value < 0 ||
            value > max ||
            (defaultValue != null &&
                (defaultValue is! int ||
                    defaultValue < 0 ||
                    defaultValue > max))) {
          return null;
        }
        initial = value;
      case 'slot_list':
        slots = _SlotList.parse(item);
        if (slots == null) return null;
        initial = -1;
      default:
        return null;
    }
    items.add(_FormItem(item, initial, slots));
  }
  final tabs = items.where((item) => item.kind == 'tabs');
  final slots = items.where((item) => item.slots != null);
  if (!items.any((item) => item.kind == 'button') ||
      tabs.length > 1 ||
      slots.length > 1 ||
      (slots.isNotEmpty &&
          (tabs.isEmpty ||
              slots.single.slots!.pages.length !=
                  tabs.single.options.length))) {
    return null;
  }
  return _RuntimeSettingsForm(
    title: form['title'] as String,
    items: items,
    tabs: tabs.singleOrNull,
    slotList: slots.singleOrNull,
    slotPreview: slotPreview,
    onSlotPreview: onSlotPreview,
  );
}

class _FormItem {
  _FormItem(this.raw, this.initial, this.slots);

  final Map<dynamic, dynamic> raw;
  final Object? initial;
  final _SlotList? slots;

  String get kind => raw['kind'] as String;
  String get id => raw['id']?.toString() ?? '';
  String get text => raw['text'] as String? ?? '';
  int? get page => raw['page'] as int?;
  String? get group => raw['group'] as String?;
  List<String> get options => (raw['options'] as List).cast<String>();
  Object? get defaultValue => raw['default'];
  bool get resetsPage => raw['action'] == 'defaults';
  int get max => raw['max'] as int;

  List<num>? get rect {
    final rect = raw['rect'];
    return rect is List && rect.length == 4 && rect.every((v) => v is num)
        ? rect.cast<num>()
        : null;
  }
}

class _SlotList {
  const _SlotList(this.columns, this.pages);

  final List<String> columns;
  final List<List<_SaveSlot>> pages;

  static _SlotList? parse(Map<dynamic, dynamic> item) {
    final columns = item['columns'];
    final rows = item['rows'];
    if (columns is! List ||
        columns.isEmpty ||
        columns.length > 16 ||
        columns.any((column) => column is! String) ||
        rows is! List ||
        rows.isEmpty ||
        rows.length > 32) {
      return null;
    }
    final pages = <List<_SaveSlot>>[];
    for (final page in rows) {
      if (page is! List || page.length > 100) return null;
      final slots = <_SaveSlot>[];
      for (final row in page) {
        if (row is! Map) return null;
        final cells = row['cells'];
        final slot = row['slot'];
        final selectable = row['selectable'];
        if (cells is! List ||
            cells.length != columns.length ||
            cells.any((cell) => cell is! String) ||
            (slot != null && (slot is! int || slot < 0)) ||
            selectable is! bool) {
          return null;
        }
        slots.add(_SaveSlot(slot as int?, selectable, cells.cast<String>()));
      }
      pages.add(slots);
    }
    return _SlotList(columns.cast<String>(), pages);
  }
}

class _SaveSlot {
  const _SaveSlot(this.slot, this.selectable, this.cells);

  final int? slot;
  final bool selectable;
  final List<String> cells;

  // The provider leaves the timestamp empty for empty slots.
  bool get hasPreview =>
      slot != null && cells.length > 3 && cells[3].isNotEmpty;
}

class _RuntimeSettingsForm extends StatefulWidget {
  const _RuntimeSettingsForm({
    required this.title,
    required this.items,
    required this.tabs,
    required this.slotList,
    this.slotPreview,
    this.onSlotPreview,
  });

  final String title;
  final List<_FormItem> items;
  final _FormItem? tabs;
  final _FormItem? slotList;
  final Stream<Uint8List?>? slotPreview;
  final ValueChanged<int?>? onSlotPreview;

  @override
  State<_RuntimeSettingsForm> createState() => _RuntimeSettingsFormState();
}

class _RuntimeSettingsFormState extends State<_RuntimeSettingsForm> {
  late final _values = {
    for (final item in widget.items)
      if (item.initial != null) item.id: item.initial!,
  };
  int _reset = 0;

  int get _page => _values[widget.tabs?.id] as int? ?? 0;
  int get _row => _values[widget.slotList?.id] as int? ?? -1;

  List<_FormItem> get _visible => [
    for (final item in widget.items)
      if (item.page == null || item.page == _page) item,
  ];

  _SaveSlot? get _selectedSlot =>
      _row < 0 ? null : widget.slotList!.slots!.pages[_page][_row];

  void _selectPage(int page) {
    setState(() {
      _values[widget.tabs!.id] = page;
      if (widget.slotList case final list?) _values[list.id] = -1;
    });
    widget.onSlotPreview?.call(null);
  }

  void _selectSlot(int index) {
    setState(() => _values[widget.slotList!.id] = index);
    final row = _selectedSlot!;
    widget.onSlotPreview?.call(row.hasPreview ? row.slot : null);
  }

  void _resetPage() {
    setState(() {
      for (final item in _visible) {
        if (item.initial != null && item.kind != 'tabs' && item.slots == null) {
          if (item.defaultValue case final value?) _values[item.id] = value;
        }
      }
      _reset++;
    });
  }

  void _submit(_FormItem action) {
    if (action.resetsPage) {
      _resetPage();
      return;
    }
    Navigator.pop(
      context,
      jsonEncode({'result': action.id, 'values': _values}),
    );
  }

  @override
  Widget build(BuildContext context) {
    final visible = _visible;
    final fields = <Widget>[];
    final fieldLabels = <_FormItem, String>{};
    final linkedLabels = <_FormItem>{};
    final slotPreview = visible.any((item) => item.kind == 'preview')
        ? _preview()
        : null;
    for (final (index, item) in visible.indexed) {
      if (item.kind != 'label' || item.text.trim().isEmpty) continue;
      final rect = item.rect;
      final next = rect == null
          ? (index + 1 < visible.length ? visible[index + 1] : null)
          : visible.where((candidate) {
              if (fieldLabels.containsKey(candidate) ||
                  (candidate.kind != 'select' && candidate.kind != 'slider')) {
                return false;
              }
              final field = candidate.rect;
              return field != null &&
                  field[0] >= rect[0] + rect[2] &&
                  field[1] < rect[1] + rect[3] &&
                  rect[1] < field[1] + field[3];
            }).firstOrNull;
      if (next != null && (next.kind == 'select' || next.kind == 'slider')) {
        fieldLabels[next] = item.text;
        linkedLabels.add(item);
      }
    }
    final radioGroups = <String>{};
    for (final item in visible) {
      final widgetForItem = switch (item.kind) {
        'label'
            when item.text.trim().isNotEmpty && !linkedLabels.contains(item) =>
          Text(item.text),
        'select' => _select(item, fieldLabels[item]),
        'tabs' => _tabs(item),
        'slot_list' => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [?slotPreview, _slots(item.slots!)],
        ),
        'preview' when widget.slotList == null => slotPreview,
        'check' => CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          title: Text(item.text),
          value: _values[item.id] as bool,
          onChanged: (value) => setState(() => _values[item.id] = value!),
        ),
        'radio' when radioGroups.add(item.group!) => _radios(
          visible.where((i) => i.kind == 'radio' && i.group == item.group),
        ),
        'slider' => _slider(item, fieldLabels[item] ?? item.text),
        'multiline' => TextFormField(
          key: ValueKey('runtime-setting-${item.id}-$_reset'),
          initialValue: _values[item.id] as String,
          decoration: InputDecoration(
            labelText: item.text.isEmpty ? null : item.text,
          ),
          minLines: 1,
          maxLines: 6,
          onChanged: (value) => _values[item.id] = value,
        ),
        _ => null,
      };
      if (widgetForItem != null) {
        fields.add(
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: widgetForItem,
          ),
        );
      }
    }

    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: fields.isEmpty
          ? null
          : SizedBox(
              width: widget.slotList == null ? 440 : 720,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: fields,
              ),
            ),
      actions: [
        for (final item in visible.where((item) => item.kind == 'button'))
          if (const {'1', 'accept', 'apply'}.contains(item.id)) ...[
            FilledButton(
              onPressed:
                  widget.slotList == null || _selectedSlot?.selectable == true
                  ? () => _submit(item)
                  : null,
              child: Text(item.text),
            ),
          ] else
            TextButton(onPressed: () => _submit(item), child: Text(item.text)),
      ],
    );
  }

  Widget _select(_FormItem item, String? label) {
    return DropdownButtonFormField<int>(
      key: ValueKey('runtime-setting-${item.id}-$_reset'),
      initialValue: _values[item.id] as int,
      isExpanded: true,
      decoration: InputDecoration(labelText: label ?? item.text),
      items: [
        for (final (index, option) in item.options.indexed)
          DropdownMenuItem(value: index, child: Text(option)),
      ],
      onChanged: (value) {
        if (value != null) _values[item.id] = value;
      },
    );
  }

  Widget _tabs(_FormItem item) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final (index, label) in item.options.indexed)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                label: Text(label),
                selected: index == _page,
                onSelected: (_) {
                  if (index != _page) _selectPage(index);
                },
              ),
            ),
        ],
      ),
    );
  }

  Widget _slots(_SlotList list) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 280),
      child: SingleChildScrollView(
        primary: false,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: DataTable(
            showCheckboxColumn: false,
            columns: [
              for (final column in list.columns)
                DataColumn(label: Text(column)),
            ],
            rows: [
              for (final (index, row) in list.pages[_page].indexed)
                DataRow(
                  selected: index == _row,
                  onSelectChanged: row.slot == null
                      ? null
                      : (_) => _selectSlot(index),
                  cells: [for (final cell in row.cells) DataCell(Text(cell))],
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget? _preview() {
    final preview = widget.slotPreview;
    if (preview == null) return null;
    return StreamBuilder<Uint8List?>(
      stream: preview,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return SizedBox(
          height: 108,
          child: bytes == null
              ? null
              : Image.memory(
                  bytes,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => const SizedBox.shrink(),
                ),
        );
      },
    );
  }

  Widget _radios(Iterable<_FormItem> controls) {
    return RadioGroup<String>(
      groupValue: controls
          .where((item) => _values[item.id] == true)
          .firstOrNull
          ?.id,
      onChanged: (selected) => setState(() {
        for (final control in controls) {
          _values[control.id] = control.id == selected;
        }
      }),
      child: Column(
        children: [
          for (final control in controls)
            RadioListTile<String>(
              contentPadding: EdgeInsets.zero,
              value: control.id,
              title: Text(control.text),
            ),
        ],
      ),
    );
  }

  Widget _slider(_FormItem item, String label) {
    final value = _values[item.id] as int;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (label.isNotEmpty) Text(label),
        Slider(
          value: value.toDouble(),
          max: item.max.toDouble(),
          divisions: item.max,
          label: '$value',
          semanticFormatterCallback: (value) => '$label ${value.round()}',
          onChanged: (value) =>
              setState(() => _values[item.id] = value.round()),
        ),
      ],
    );
  }
}
