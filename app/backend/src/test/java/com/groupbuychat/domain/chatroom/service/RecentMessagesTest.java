package com.groupbuychat.domain.chatroom.service;

import com.groupbuychat.domain.chatroom.dto.response.ChatMessageResponse;
import com.groupbuychat.domain.chatroom.entity.ChatMessage;
import com.groupbuychat.domain.chatroom.repository.ChatMessageRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;

import java.util.Comparator;
import java.util.List;
import java.util.stream.IntStream;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * 최근 메시지는 DB 에서 읽음 (2026-12-05 장애 시험 E3: Redis 캐시가 전환 중 메시지를 놓친 채 남던 문제)
 */
@SpringBootTest
@ActiveProfiles("test")
class RecentMessagesTest {

    @Autowired ChatMessageService service;
    @Autowired ChatMessageRepository messageRepository;

    @BeforeEach
    void setUp() {
        messageRepository.deleteAll();
        messageRepository.saveAll(IntStream.range(0, 120).mapToObj(i -> talk(2000L, "m" + i)).toList());
        messageRepository.saveAll(IntStream.range(0, 5).mapToObj(i -> talk(2001L, "other" + i)).toList());
    }

    @Test
    void 최신순으로_요청한_개수만큼_DB에서_읽는다() {
        List<ChatMessageResponse> recent = service.getRecentMessages(2000L, 50);

        assertThat(recent).hasSize(50);
        assertThat(recent).extracting(ChatMessageResponse::getChatRoomId).containsOnly(2000L);
        assertThat(recent).extracting(ChatMessageResponse::getId)
                .isSortedAccordingTo(Comparator.reverseOrder());
        assertThat(recent.get(0).getContent()).isEqualTo("m119"); // 가장 최근 메시지가 맨 앞
    }

    @Test
    void 개수는_1에서_100_사이로_제한한다() {
        assertThat(service.getRecentMessages(2000L, 500)).hasSize(ChatMessageService.MAX_RECENT);
        assertThat(service.getRecentMessages(2000L, 0)).hasSize(1);
        assertThat(service.getRecentMessages(2001L, 50)).hasSize(5);
    }

    private static ChatMessage talk(Long roomId, String content) {
        return ChatMessage.builder().chatRoomId(roomId).senderId(1L).senderNickname("u")
                .type(ChatMessage.MessageType.TALK).content(content).build();
    }
}
