package com.groupbuychat.global.config;

import com.groupbuychat.domain.chatroom.service.ChatBroadcaster;
import lombok.extern.slf4j.Slf4j;
import org.springframework.boot.context.event.ApplicationReadyEvent;
import org.springframework.context.event.ContextClosedEvent;
import org.springframework.context.event.EventListener;
import org.springframework.data.redis.connection.RedisConnectionFactory;
import org.springframework.data.redis.listener.ChannelTopic;
import org.springframework.data.redis.listener.RedisMessageListenerContainer;
import org.springframework.stereotype.Component;

import java.time.Duration;

/**
 * Redis 채팅 채널(chat:broadcast) 구독을 앱이 뜬 뒤 백그라운드에서 시작함.
 *
 * 컨테이너를 Spring 빈으로 두면 앱 시작 시 자동으로 구독을 시도하고, 그때 Redis 가
 * 죽어 있으면 앱 자체가 뜨지 않음. 그래서 직접 만들어 연결될 때까지 재시도함.
 * 그동안 보낸 메시지는 ChatBroadcaster 의 대체 경로로 같은 서버 사용자에게만 전달됨.
 * 한 번 구독된 뒤 Redis 가 끊기면 컨테이너가 스스로 다시 연결함.
 */
@Slf4j
@Component
public class ChatSubscriptionStarter {

    private static final Duration RETRY_INTERVAL = Duration.ofSeconds(5);

    private final RedisMessageListenerContainer container = new RedisMessageListenerContainer();
    private volatile boolean closing;

    public ChatSubscriptionStarter(RedisConnectionFactory connectionFactory, ChatBroadcaster chatBroadcaster) {
        container.setConnectionFactory(connectionFactory);
        container.addMessageListener(chatBroadcaster, new ChannelTopic(ChatBroadcaster.CHANNEL));
        container.afterPropertiesSet();
    }

    @EventListener(ApplicationReadyEvent.class)
    public void startSubscription() {
        Thread.ofVirtual().name("chat-subscription-starter").start(() -> {
            int attempt = 0;
            boolean subscribed = false;
            // container.isRunning() 으로 판단하면 안 됨: 첫 구독이 실패해도 컨테이너는 "실행 중"으로
            // 남아 재시도가 멈춤 (2026-12-03 확인). 성공 여부를 직접 기록하고, 실패하면 stop() 으로 되돌림
            while (!closing && !subscribed) {
                attempt++;
                try {
                    container.start();
                    subscribed = true;
                    log.info("Redis 채팅 채널 구독 시작 ({}번째 시도)", attempt);
                } catch (Exception e) {
                    try {
                        container.stop();
                    } catch (Exception ignored) {
                        // 이미 멈춘 상태
                    }
                    if (attempt == 1 || attempt % 12 == 0) { // 처음과 1분마다만 경고
                        log.warn("Redis 채팅 채널 구독 실패, {}초 후 재시도 ({}번째): {}",
                                RETRY_INTERVAL.toSeconds(), attempt, e.getMessage());
                    }
                    try {
                        Thread.sleep(RETRY_INTERVAL);
                    } catch (InterruptedException ie) {
                        Thread.currentThread().interrupt();
                        return;
                    }
                }
            }
        });
    }

    @EventListener(ContextClosedEvent.class)
    public void stopSubscription() throws Exception {
        closing = true;
        container.destroy();
    }

    /** 구독 중인지 (테스트·운영 확인용) */
    public boolean isSubscribed() {
        return container.isRunning();
    }
}
