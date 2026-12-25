"""Shared process protocol for the assistant providers."""

import json


class RequestError(Exception):
    pass


class AuthenticationError(RequestError):
    """The native subscription login requires attention."""


class OutputLimitError(RequestError):
    """A provider response exceeded a transport or inference limit."""


def emit(**event):
    print(json.dumps(event, ensure_ascii=False), flush=True)
