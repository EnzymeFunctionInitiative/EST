import sys

from pyEFI.exit_codes import EFIUsageError


def parse_proxies(proxies: list[str] | None) -> dict[str, int] | None:
    """
    Convert ["key1:value1", "key2:value2",...] into {"key1": value1, "key2": value2, ...}

    Raises EFIUsageError on parse failure. Used to get proxy image generation info from CLI arguments

    Parameters
    ----------
        proxies
            list of "key:value" proxy pairs from argparse option

    Returns
    -------
        ``None`` if proxies is None, dict of string keys and int values otherwise
    """
    if proxies is None:
        return None
    sizes = {}
    for proxy in proxies:
        components = proxy.split(":")
        if len(components) != 2:
            raise EFIUsageError(f"Proxy '{proxy}' is not in KEY:VALUE format")
        alias, dpi_str = components
        try:
            dpi = int(dpi_str)
        except ValueError as e:
            raise EFIUsageError(f"Could not parse '{dpi_str}' for size '{alias}' as int") from e
        if dpi > 96:
            print(f"DPI for '{alias}' is > 96, not adding to proxy list", file=sys.stderr)
        else:
            sizes[alias] = dpi
    return sizes
