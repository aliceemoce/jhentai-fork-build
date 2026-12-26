/// Google OAuth 2.0 installed-app 配置。
///
/// 公开源码不保存客户端密钥；需要在构建时通过 --dart-define 提供：
///   GOOGLE_OAUTH_CLIENT_ID / GOOGLE_OAUTH_CLIENT_SECRET
const String googleOAuthClientId = String.fromEnvironment('GOOGLE_OAUTH_CLIENT_ID');
const String googleOAuthClientSecret = String.fromEnvironment('GOOGLE_OAUTH_CLIENT_SECRET');
const String googleOAuthAuthEndpoint = 'https://accounts.google.com/o/oauth2/v2/auth';
const String googleOAuthTokenEndpoint = 'https://oauth2.googleapis.com/token';
const String googleOAuthUserInfoEndpoint = 'https://www.googleapis.com/oauth2/v3/userinfo';
const String googleDriveFileScope = 'https://www.googleapis.com/auth/drive';
const String googleUserInfoEmailScope = 'https://www.googleapis.com/auth/userinfo.email';
const String googleOAuthScopes =
    'openid $googleUserInfoEmailScope $googleDriveFileScope';