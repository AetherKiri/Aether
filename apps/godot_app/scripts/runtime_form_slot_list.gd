extends Tree

var page_rows: Array = []
var page_index := 0

signal slot_selected(row: Dictionary)

func configure(spec: Dictionary) -> void:
    hide_root = true
    columns = spec.columns.size()
    column_titles_visible = true
    select_mode = Tree.SELECT_ROW
    allow_reselect = true
    page_rows = spec.rows
    for i in range(columns):
        set_column_title(i, String(spec.columns[i]))
        set_column_expand(i, true)
        set_column_expand_ratio(i, int(spec.widths[i]))
        set_column_custom_minimum_width(i, 18)
    item_selected.connect(func() -> void:
        if get_selected() != null:
            slot_selected.emit(get_selected().get_metadata(0))
    )

func show_page(index: int) -> void:
    page_index = index
    clear()
    var root_item := create_item()
    if index >= 0 and index < page_rows.size():
        for row: Dictionary in page_rows[index]:
            var entry := create_item(root_item)
            entry.set_metadata(0, row)
            for column in range(columns):
                entry.set_text(column, String(row.cells[column]))
    slot_selected.emit({})

func selection_index() -> int:
    return get_selected().get_index() if get_selected() != null else -1

func select_row(index: int) -> void:
    if get_root() != null and index >= 0 and index < get_root().get_child_count():
        get_root().get_child(index).select(0)
