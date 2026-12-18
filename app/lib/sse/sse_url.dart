// SSE 地址拼接:web 端 EventSource 不能设 header,token 只能进 query。
// 纯 Dart、不 import dart:html,方便单测;IO 端与此无关(token 走 header)。
Uri sseUri(String url, String token) {
  final u = Uri.parse(url);
  return u.replace(queryParameters: {...u.queryParameters, 'token': token});
}
