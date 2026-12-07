// SPDX-License-Identifier: MIT
// Public installed-application identifiers from @mariozechner/pi-ai 0.55.3.
// Not account credentials. Never substitute private web-app client secrets.
export const CLIENTS = {
  "google-gemini-cli": {
    "clientId": "681255809395-oo8ft2oprdrnp9e3aqf6av3hmdib135j.apps.googleusercontent.com",
    "clientSecret": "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",
    "port": 8085,
    "path": "/oauth2callback",
    "scopes": [
      "https://www.googleapis.com/auth/cloud-platform",
      "https://www.googleapis.com/auth/userinfo.email",
      "https://www.googleapis.com/auth/userinfo.profile"
    ]
  },
  "google-antigravity": {
    "clientId": "1071006060591-tmhssin2h21lcre235vtolojh4g403ep.apps.googleusercontent.com",
    "clientSecret": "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",
    "port": 51121,
    "path": "/oauth-callback",
    "scopes": [
      "https://www.googleapis.com/auth/cloud-platform",
      "https://www.googleapis.com/auth/userinfo.email",
      "https://www.googleapis.com/auth/userinfo.profile",
      "https://www.googleapis.com/auth/cclog",
      "https://www.googleapis.com/auth/experimentsandconfigs"
    ]
  }
}
