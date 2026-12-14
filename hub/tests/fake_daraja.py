"""A pretend Safaricom for tests: httpx.MockTransport answers instead of the internet."""

import json

import httpx


class FakeSafaricom:
    def __init__(self):
        self.requests: list[httpx.Request] = []
        self.stk_response = (
            200,
            {
                "MerchantRequestID": "29115-34620561-1",
                "CheckoutRequestID": "ws_CO_191220191020363925",
                "ResponseCode": "0",
                "ResponseDescription": "Success. Request accepted for processing",
                "CustomerMessage": "Success. Request accepted for processing",
            },
        )
        self.query_response = (
            500,
            {
                "requestId": "x",
                "errorCode": "500.001.1001",
                "errorMessage": "The transaction is being processed",
            },
        )
        self.token_calls = 0
        self.push_calls = 0

    def handler(self, request: httpx.Request) -> httpx.Response:
        self.requests.append(request)
        path = request.url.path
        if path == "/oauth/v1/generate":
            self.token_calls += 1
            return httpx.Response(200, json={"access_token": "fake-token", "expires_in": "3599"})
        if path == "/mpesa/stkpush/v1/processrequest":
            self.push_calls += 1
            body = dict(self.stk_response[1])
            if self.push_calls > 1 and "CheckoutRequestID" in body:  # real IDs are unique
                body["CheckoutRequestID"] += f"-{self.push_calls}"
            return httpx.Response(self.stk_response[0], json=body)
        if path == "/mpesa/stkpushquery/v1/query":
            return httpx.Response(self.query_response[0], json=self.query_response[1])
        return httpx.Response(404)

    def client(self) -> httpx.Client:
        return httpx.Client(transport=httpx.MockTransport(self.handler))

    def last_json(self, path: str) -> dict:
        for r in reversed(self.requests):
            if r.url.path == path:
                return json.loads(r.content)
        raise AssertionError(f"no request to {path}")


def callback_body(
    checkout_id: str, code: int, *, receipt: str = "NLJ7RT61SV", amount: int = 650
) -> dict:
    """Shape as given by third-party guides (VERIFY AGAINST OFFICIAL DOCS)."""
    stk = {
        "MerchantRequestID": "29115-34620561-1",
        "CheckoutRequestID": checkout_id,
        "ResultCode": code,
        "ResultDesc": "The service request is processed successfully."
        if code == 0
        else "Request cancelled by user",
    }
    if code == 0:
        stk["CallbackMetadata"] = {
            "Item": [
                {"Name": "Amount", "Value": amount},
                {"Name": "MpesaReceiptNumber", "Value": receipt},
                {"Name": "TransactionDate", "Value": 20261214103005},
                {"Name": "PhoneNumber", "Value": 254712345678},
            ]
        }
    return {"Body": {"stkCallback": stk}}
