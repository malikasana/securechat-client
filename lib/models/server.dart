import 'dart:convert';

class Server {
  final String id;
  final String url;
  final String name;
  final String memberId;
  final String displayName;
  final String rsaPrivateKey;
  final String rsaPublicKey;
  final String curve25519PrivateKey;
  final String curve25519PublicKey;
  final bool isFounder;
  final int joinedAt;

  Server({
    required this.id,
    required this.url,
    required this.name,
    required this.memberId,
    required this.displayName,
    required this.rsaPrivateKey,
    required this.rsaPublicKey,
    required this.curve25519PrivateKey,
    required this.curve25519PublicKey,
    required this.isFounder,
    required this.joinedAt,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'url': url,
    'name': name,
    'member_id': memberId,
    'display_name': displayName,
    'rsa_private_key': rsaPrivateKey,
    'rsa_public_key': rsaPublicKey,
    'curve25519_private_key': curve25519PrivateKey,
    'curve25519_public_key': curve25519PublicKey,
    'is_founder': isFounder,
    'joined_at': joinedAt,
  };

  factory Server.fromJson(Map<String, dynamic> json) => Server(
    id: json['id'],
    url: json['url'],
    name: json['name'],
    memberId: json['member_id'],
    displayName: json['display_name'],
    rsaPrivateKey: json['rsa_private_key'],
    rsaPublicKey: json['rsa_public_key'],
    curve25519PrivateKey: json['curve25519_private_key'],
    curve25519PublicKey: json['curve25519_public_key'],
    isFounder: json['is_founder'],
    joinedAt: json['joined_at'],
  );

  String toJsonString() => jsonEncode(toJson());

  factory Server.fromJsonString(String str) =>
      Server.fromJson(jsonDecode(str));
}