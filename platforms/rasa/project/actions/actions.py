"""The tool step: Rasa calls this custom action, which calls the order endpoint."""
import asyncio
import json
import os
import urllib.request
from typing import Any, Dict, List, Text

from rasa_sdk import Action, Tracker
from rasa_sdk.executor import CollectingDispatcher

TOOL_URL = os.environ.get("TOOL_URL", "http://mock:11434").rstrip("/")


def _fetch(order_id: str) -> Dict[str, Any]:
    with urllib.request.urlopen(f"{TOOL_URL}/tools/orders/{order_id}", timeout=10) as res:
        return json.load(res)


class ActionLookupOrder(Action):
    def name(self) -> Text:
        return "action_lookup_order"

    async def run(self, dispatcher: CollectingDispatcher, tracker: Tracker,
                  domain: Dict[Text, Any]) -> List[Dict[Text, Any]]:
        order_id = tracker.get_slot("order_id") or "UNKNOWN"
        try:
            # The SDK has no async HTTP client; a thread keeps the event loop free.
            order = await asyncio.get_running_loop().run_in_executor(None, _fetch, order_id)
        except Exception as e:  # the answer then lacks the reference and the turn fails
            dispatcher.utter_message(text=f"[S3] I could not look up order {order_id}: {e}")
            return []
        dispatcher.utter_message(
            text=f"[S3] Order {order_id} is {order['status']} with {order['carrier']}. "
                 f"Expected delivery: {order['eta']}. Reference {order['ref']}.")
        return []
