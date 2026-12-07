package com.groupbuychat.domain.groupbuying.service;

import com.groupbuychat.domain.chatroom.entity.ChatMessage;
import com.groupbuychat.domain.chatroom.repository.ChatMessageRepository;
import com.groupbuychat.domain.groupbuying.dto.response.GroupBuyingListResponse;
import com.groupbuychat.domain.groupbuying.dto.response.GroupBuyingPostResponse;
import com.groupbuychat.domain.groupbuying.entity.GroupBuyingPost;
import com.groupbuychat.domain.groupbuying.repository.GroupBuyingPostRepository;
import com.groupbuychat.domain.member.entity.Member;
import com.groupbuychat.domain.member.repository.MemberRepository;
import jakarta.persistence.EntityManagerFactory;
import org.hibernate.SessionFactory;
import org.hibernate.stat.Statistics;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;

import java.time.LocalDateTime;
import java.util.List;

import static org.assertj.core.api.Assertions.assertThat;

/**
 * 공동구매 목록 (2026-12-04 부하 테스트에서 찾은 병목)
 * - 이전: 페이지 없이 글 전체 + 글마다 작성자·메시지 수 쿼리 (1 + 2N)
 * - 이후: 페이지(기본 20, 최대 50) + 작성자·메시지 수를 각각 한 번에
 */
@SpringBootTest(properties = "spring.jpa.properties.hibernate.generate_statistics=true")
@ActiveProfiles("test")
class GroupBuyingListQueryTest {

    @Autowired GroupBuyingService service;
    @Autowired GroupBuyingPostRepository postRepository;
    @Autowired MemberRepository memberRepository;
    @Autowired ChatMessageRepository messageRepository;
    @Autowired EntityManagerFactory emf;

    @BeforeEach
    void setUp() {
        messageRepository.deleteAll();
        postRepository.deleteAll();
        memberRepository.deleteAll();
        // 작성자 5명, 글 30개, 글마다 채팅방 id 를 다르게 두고 첫 글의 방에만 메시지 3개
        List<Member> members = memberRepository.saveAll(java.util.stream.IntStream.range(0, 5)
                .mapToObj(i -> Member.builder().email("m" + i + "@t.test").password("x").nickname("작성자" + i).build())
                .toList());
        for (int i = 0; i < 30; i++) {
            postRepository.save(GroupBuyingPost.builder()
                    .chatRoomId(1000L + i).creatorId(members.get(i % 5).getId())
                    .title("글" + i).content("c").category("식품").region("수지구")
                    .targetAmount(1000).targetParticipants(2).deadline(LocalDateTime.now().plusDays(1)).build());
        }
        for (int i = 0; i < 3; i++) {
            messageRepository.save(ChatMessage.builder().chatRoomId(1000L).senderId(members.get(0).getId())
                    .senderNickname("작성자0").type(ChatMessage.MessageType.TALK).content("hi").build());
        }
    }

    @Test
    void list_is_paged_newest_first_with_constant_queries() {
        Statistics stats = emf.unwrap(SessionFactory.class).getStatistics();
        stats.clear();

        GroupBuyingListResponse first = service.getPosts(null, null, 0, 20);

        assertThat(first.getPosts()).hasSize(20);
        assertThat(first.getHasNext()).isTrue();
        assertThat(first.getPosts().get(0).getTitle()).isEqualTo("글29"); // 최신순
        // 글 목록 1 + 작성자 1 + 메시지 수 1. 글 수(20)에 비례하지 않아야 함
        assertThat(stats.getPrepareStatementCount()).isLessThanOrEqualTo(3);

        GroupBuyingListResponse second = service.getPosts(null, null, 1, 20);
        assertThat(second.getPosts()).hasSize(10);
        assertThat(second.getHasNext()).isFalse();

        // 묶어서 가져온 값이 글마다 맞게 붙는지
        GroupBuyingPostResponse oldest = second.getPosts().get(9);
        assertThat(oldest.getTitle()).isEqualTo("글0");
        assertThat(oldest.getCreatorNickname()).isEqualTo("작성자0");
        assertThat(oldest.getChatRoomMessageCount()).isEqualTo(3L);
        assertThat(second.getPosts().get(8).getChatRoomMessageCount()).isZero();
    }

    @Test
    void page_size_is_capped() {
        assertThat(service.getPosts(null, null, 0, 1000).getPosts()).hasSize(30); // 최대 50 → 30개 전부
        assertThat(service.getPosts("수지", null, 0, 5).getPosts()).hasSize(5);
    }
}
