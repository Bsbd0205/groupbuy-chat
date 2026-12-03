package com.groupbuychat.domain.chatroom.service;

import com.groupbuychat.domain.chatroom.entity.ChatRoom;
import com.groupbuychat.domain.chatroom.entity.ChatRoomType;
import com.groupbuychat.domain.chatroom.repository.ChatMessageRepository;
import com.groupbuychat.domain.chatroom.repository.ChatParticipantRepository;
import com.groupbuychat.domain.chatroom.repository.ChatRoomBanRepository;
import com.groupbuychat.domain.chatroom.repository.ChatRoomRepository;
import com.groupbuychat.domain.groupbuying.repository.GroupBuyingParticipantRepository;
import com.groupbuychat.domain.groupbuying.repository.GroupBuyingPostRepository;
import com.groupbuychat.domain.member.entity.Member;
import com.groupbuychat.domain.member.repository.MemberRepository;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import java.util.Optional;

import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyLong;
import static org.mockito.ArgumentMatchers.anyString;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

class ChatRoomServiceTest {

    private final ChatRoomRepository chatRoomRepository = mock(ChatRoomRepository.class);
    private final ChatParticipantRepository participantRepository = mock(ChatParticipantRepository.class);
    private final MemberRepository memberRepository = mock(MemberRepository.class);
    private final ChatMessageService chatMessageService = mock(ChatMessageService.class);
    private final ChatRoomBanRepository banRepository = mock(ChatRoomBanRepository.class);

    private final ChatRoomService service = new ChatRoomService(
            chatRoomRepository, participantRepository, mock(ChatMessageRepository.class), memberRepository,
            chatMessageService, banRepository,
            mock(GroupBuyingPostRepository.class), mock(GroupBuyingParticipantRepository.class));

    @BeforeEach
    void setUp() {
        ChatRoom room = ChatRoom.builder()
                .name("등산 모임").type(ChatRoomType.SMALL_GROUP).creatorId(1L)
                .region("수지구").maxParticipants(10).build();
        when(chatRoomRepository.findById(7L)).thenReturn(Optional.of(room));
        when(memberRepository.findById(2L)).thenReturn(Optional.of(mock(Member.class)));
    }

    /** 이미 참여 중인 방에 다시 '입장'해도 입장 메시지가 또 생기지 않아야 함 (2026-12-03 사용자 확인 버그) */
    @Test
    void rejoin_does_not_create_enter_message_again() {
        when(participantRepository.existsByChatRoomIdAndMemberId(7L, 2L)).thenReturn(true);

        service.joinChatRoomWithMessage(7L, 2L, "guest");

        verify(chatMessageService, never()).createEnterMessage(anyLong(), anyLong(), anyString());
        verify(participantRepository, never()).save(any());
    }

    @Test
    void first_join_creates_enter_message_once() {
        when(participantRepository.existsByChatRoomIdAndMemberId(7L, 2L)).thenReturn(false);

        service.joinChatRoomWithMessage(7L, 2L, "guest");

        verify(participantRepository, times(1)).save(any());
        verify(chatMessageService, times(1)).createEnterMessage(7L, 2L, "guest");
    }
}
