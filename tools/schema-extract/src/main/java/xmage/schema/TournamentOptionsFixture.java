package xmage.schema;

import mage.constants.MatchBufferTime;
import mage.constants.MatchTimeLimit;
import mage.constants.MultiplayerAttackOption;
import mage.constants.RangeOfInfluence;
import mage.constants.SkillLevel;
import mage.game.match.MatchOptions;
import mage.game.mulligan.MulliganType;
import mage.game.tournament.LimitedOptions;
import mage.game.tournament.TournamentOptions;
import mage.players.PlayerType;

import java.io.ObjectOutputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.Collections;
import java.util.LinkedHashSet;

/** Emits a stock TournamentOptions + LimitedOptions object graph for Rust wire tests. */
public final class TournamentOptionsFixture {
    private TournamentOptionsFixture() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length != 1) {
            throw new IllegalArgumentException("usage: TournamentOptionsFixture <output-file>");
        }

        TournamentOptions options = new TournamentOptions("Friday Draft", "Two Player Duel", false);
        options.setTournamentType("SWISS");
        options.getPlayerTypes().add(PlayerType.HUMAN);
        options.getPlayerTypes().add(PlayerType.HUMAN);
        options.setNumberRounds(3);
        options.setQuitRatio(100);
        options.setMinimumRating(0);
        options.setPlaneChase(false);
        options.setWatchingAllowed(true);
        options.setPassword(null);

        MatchOptions match = options.getMatchOptions();
        match.getPlayerTypes().add(PlayerType.HUMAN);
        match.getPlayerTypes().add(PlayerType.HUMAN);
        match.setDeckType("Constructed - Freeform");
        match.setMatchTimeLimit(MatchTimeLimit.MIN__25);
        match.setMatchBufferTime(MatchBufferTime.NONE);
        match.setAttackOption(MultiplayerAttackOption.MULTIPLE);
        match.setSkillLevel(SkillLevel.CASUAL);
        match.setRange(RangeOfInfluence.ALL);
        match.setWinsNeeded(2);
        match.setRollbackTurnsAllowed(true);
        match.setSpectatorsAllowed(true);
        match.setRated(false);
        match.setPassword("");
        match.setQuitRatio(100);
        match.setMinimumRating(0);
        match.setEdhPowerLevel(0);
        match.setBannedUsers(new LinkedHashSet<>());
        match.setLimited(true);
        match.setFreeMulligans(0);
        match.setMullgianType(MulliganType.GAME_DEFAULT);
        match.setCustomStartLifeEnabled(false);
        match.setCustomStartLife(20);
        match.setCustomStartHandSizeEnabled(false);
        match.setCustomStartHandSize(7);
        match.setPlaneChase(false);
        match.setPerPlayerEmblemCards(Collections.emptySet());
        match.setGlobalEmblemCards(Collections.emptySet());

        LimitedOptions limited = new LimitedOptions();
        limited.setConstructionTime(25);
        limited.setIsJumpstart(false);
        limited.setIsRandom(false);
        limited.setIsReshuffled(false);
        limited.setIsRichMan(false);
        limited.setNumberBoosters(6);
        limited.setDraftCubeName(null);
        limited.setJumpstartPacks(null);
        limited.setCubeFromDeck(null);
        limited.setDraftCube(null);
        limited.getSetCodes().add("M21");
        limited.getSetCodes().add("KHM");
        options.setLimitedOptions(limited);

        try (ObjectOutputStream output = new ObjectOutputStream(Files.newOutputStream(Path.of(args[0])))) {
            output.writeObject(options);
        }
    }
}
