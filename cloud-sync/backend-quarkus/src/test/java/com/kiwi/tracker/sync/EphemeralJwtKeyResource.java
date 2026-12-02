package com.kiwi.tracker.sync;

import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;
import io.smallrye.jwt.build.Jwt;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.PrivateKey;
import java.time.Duration;
import java.util.Base64;
import java.util.Map;
import java.util.Set;

/**
 * Generates an ephemeral in-memory RSA-2048 keypair at test boot so zero .pem files touch disk or Git.
 */
public class EphemeralJwtKeyResource implements QuarkusTestResourceLifecycleManager {

    private static volatile PrivateKey signingKey;

    @Override
    public Map<String, String> start() {
        try {
            KeyPairGenerator generator = KeyPairGenerator.getInstance("RSA");
            generator.initialize(2048);
            KeyPair keyPair = generator.generateKeyPair();
            signingKey = keyPair.getPrivate();

            String publicPem = "-----BEGIN PUBLIC KEY-----\n"
                    + Base64.getMimeEncoder(64, "\n".getBytes()).encodeToString(keyPair.getPublic().getEncoded())
                    + "\n-----END PUBLIC KEY-----";

            return Map.of(
                    "mp.jwt.verify.publickey", publicPem,
                    "mp.jwt.verify.issuer", "https://auth.pulsefind.kiwi"
            );
        } catch (Exception ex) {
            throw new IllegalStateException("Failed to generate ephemeral RSA keypair for @QuarkusTest", ex);
        }
    }

    @Override
    public void stop() {
        signingKey = null;
    }

    public static String issueValidBearerToken(String subject) {
        if (signingKey == null) {
            throw new IllegalStateException("Ephemeral signing key not initialized");
        }
        return Jwt.issuer("https://auth.pulsefind.kiwi")
                .upn(subject)
                .subject(subject)
                .groups(Set.of("tracker:write", "tracker:read"))
                .expiresIn(Duration.ofMinutes(15))
                .sign(signingKey);
    }
}
