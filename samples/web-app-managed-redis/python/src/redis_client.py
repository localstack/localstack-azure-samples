import json
import logging
import os

import redis
from redis_entraid.cred_provider import create_from_default_azure_credential

# A child of the application's logger, whose records the Microsoft OpenTelemetry Distro sends to Application Insights
logger = logging.getLogger(f"webapp.{__name__}")

# The scope of a Microsoft Entra token for Azure Managed Redis
REDIS_TOKEN_SCOPE = "https://redis.azure.com/.default"

# Writes a field of a hash only while the field exists, in one atomic step: an update never brings back an activity
# deleted since it was read. KEYS[1] is the hash, ARGV[1] the field and ARGV[2] its new value; it returns 1 when it
# wrote the field, 0 when the field was gone.
UPDATE_IF_EXISTS_SCRIPT = """
if redis.call('HEXISTS', KEYS[1], ARGV[1]) == 1 then
    redis.call('HSET', KEYS[1], ARGV[1], ARGV[2])
    return 1
end
return 0
"""


class RedisClient:
    """The activities of a user, as the fields of one Redis hash: the id of each activity names a field, whose value
    is the activity as JSON ({id, username, activity, timestamp})."""

    def __init__(self, host: str, port: int, access_key: str | None, username: str):
        # With the access key, the client authenticates with AUTH <key>. Without one, it authenticates with Microsoft
        # Entra ID: DefaultAzureCredential gets a token for the web app's managed identity (the one AZURE_CLIENT_ID
        # names, for a user-assigned identity), and the client sends AUTH <object id> <token>, renewing the token before
        # it expires. The access policy assignment of the identity decides what it may do. Azure Managed Redis serves
        # TLS only, on the host name of the cluster and the port of its database.
        if access_key:
            self.client = redis.Redis(host=host, port=port, ssl=True, password=access_key, decode_responses=True)
        else:
            logger.info("Authenticating to Azure Managed Redis with Microsoft Entra ID")
            credential_provider = create_from_default_azure_credential((REDIS_TOKEN_SCOPE,))
            self.client = redis.Redis(
                host=host, port=port, ssl=True, credential_provider=credential_provider, decode_responses=True
            )
        self.key = f"vacationplanner:activities:{username}"
        self.update_if_exists = self.client.register_script(UPDATE_IF_EXISTS_SCRIPT)

    @classmethod
    def from_env(cls, username: str) -> "RedisClient":
        return cls(
            host=os.environ["AZURE_REDIS_HOST"],
            port=int(os.environ["AZURE_REDIS_PORT"]),
            access_key=os.getenv("AZURE_REDIS_ACCESS_KEY"),
            username=username,
        )

    def ping(self) -> bool:
        return bool(self.client.ping())

    def insert_document(self, document: dict) -> None:
        self.client.hset(self.key, document["id"], json.dumps(document))

    def read_documents(self) -> list[dict]:
        """The activities of the user, oldest first."""
        documents = [json.loads(value) for value in self.client.hgetall(self.key).values()]
        return sorted(documents, key=lambda document: document.get("timestamp", ""))

    def update_document_by_id(self, doc_id: str, updates: dict) -> dict | None:
        """Apply the updates to the activity with the id; return the updated activity, or None when none has it."""
        value = self.client.hget(self.key, doc_id)
        if value is None:
            return None
        document = json.loads(value)
        document.update(updates)
        if not self.update_if_exists(keys=[self.key], args=[doc_id, json.dumps(document)]):
            return None
        return document

    def delete_document_by_id(self, doc_id: str) -> bool:
        """Delete the activity with the id; return False when none has it. Other failures raise."""
        return self.client.hdel(self.key, doc_id) > 0
