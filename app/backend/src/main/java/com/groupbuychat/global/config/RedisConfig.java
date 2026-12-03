package com.groupbuychat.global.config;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.SerializationFeature;
import com.fasterxml.jackson.datatype.jsr310.JavaTimeModule;
import io.lettuce.core.ClientOptions;
import org.springframework.boot.autoconfigure.data.redis.LettuceClientConfigurationBuilderCustomizer;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.data.redis.connection.RedisConnectionFactory;
import org.springframework.data.redis.core.RedisTemplate;
import org.springframework.data.redis.serializer.GenericJackson2JsonRedisSerializer;
import org.springframework.data.redis.serializer.StringRedisSerializer;

/**
 * Redis 연결은 Spring Boot 자동 설정(spring.data.redis.*)을 그대로 사용함.
 *
 * 예전에는 연결을 직접 만들어 spring.data.redis.timeout(3초)이 적용되지 않았고,
 * Lettuce 기본값 60초가 쓰였음. 그래서 Redis 가 죽으면 Redis 를 쓰는 요청 하나가
 * 2분씩 멈췄음 (2026-12-03 docker compose stop redis 로 확인).
 */
@Configuration
public class RedisConfig {

    /**
     * Redis 와 연결이 끊긴 동안에는 명령을 쌓아 두지 않고 바로 실패시킴.
     * 기본 동작은 재연결될 때까지 명령을 대기열에 넣고 timeout 까지 기다리는 것이라,
     * 장애 중 모든 채팅 요청이 3초씩 늦어짐. 바로 실패하면 호출하는 쪽의 대체 경로
     * (DB 조회, 같은 서버 전달)가 즉시 동작함. 재연결은 그대로 백그라운드에서 계속됨.
     */
    @Bean
    public LettuceClientConfigurationBuilderCustomizer failFastWhenRedisDisconnected() {
        return builder -> builder.clientOptions(ClientOptions.builder()
                .autoReconnect(true)
                .disconnectedBehavior(ClientOptions.DisconnectedBehavior.REJECT_COMMANDS)
                .build());
    }

    /**
     * Redis 데이터 저장/조회를 위한 RedisTemplate 빈 생성
     * - Key: String 타입으로 직렬화
     * - Value: JSON 타입으로 직렬화 (LocalDateTime 지원)
     */
    @Bean
    public RedisTemplate<String, Object> redisTemplate(RedisConnectionFactory connectionFactory) {
        RedisTemplate<String, Object> template = new RedisTemplate<>();
        template.setConnectionFactory(connectionFactory);

        // ObjectMapper 설정 (LocalDateTime 직렬화 지원)
        ObjectMapper objectMapper = new ObjectMapper();
        objectMapper.registerModule(new JavaTimeModule());  // Java 8 날짜/시간 API 지원
        objectMapper.disable(SerializationFeature.WRITE_DATES_AS_TIMESTAMPS);  // ISO-8601 형식 사용

        // JSON 직렬화 설정
        GenericJackson2JsonRedisSerializer serializer =
                new GenericJackson2JsonRedisSerializer(objectMapper);

        // Key Serializer: String
        StringRedisSerializer stringSerializer = new StringRedisSerializer();

        // 기본 Serializer 설정
        template.setDefaultSerializer(serializer);

        // Key-Value Serializer 설정
        template.setKeySerializer(stringSerializer);
        template.setValueSerializer(serializer);

        // Hash Key-Value Serializer 설정
        template.setHashKeySerializer(stringSerializer);
        template.setHashValueSerializer(serializer);

        // 설정 완료 후 초기화
        template.afterPropertiesSet();

        return template;
    }
    // 채팅 브로드캐스트 채널 구독은 ChatSubscriptionStarter 가 직접 관리함 (Redis 없이도 앱이 뜨도록)
}
