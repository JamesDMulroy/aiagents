"""Select available items for open slots."""


def next_slot_items(open_ids: list[str], busy_ids: list[str], slots: int) -> list[str]:
    """Return the first available, unique item IDs for the requested slots.

    Args:
        open_ids: Item IDs in their preferred list order.
        busy_ids: Item IDs that are already assigned to a slot.
        slots: Maximum number of item IDs to return.

    Returns:
        The available item IDs from ``open_ids``, preserving order.

    Raises:
        TypeError: If an argument does not support the required operations.
    """
    if slots <= 0:
        return []

    busy = set(busy_ids)
    selected = []
    seen = set()
    for item_id in open_ids:
        if item_id not in busy and item_id not in seen:
            selected.append(item_id)
            seen.add(item_id)
            if len(selected) == slots:
                break
    return selected
